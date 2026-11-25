import fcntl
import io
import os
import socket
import struct
import subprocess
import sys
import threading
import time

import cbor2

SWTPM = sys.argv[1]
SWTPM_SOCKET = "/run/fake-nitrotpm/swtpm.sock"

VTPM_PROXY_IOC_NEW_DEV = 0xC014A100
VTPM_PROXY_FLAG_TPM2 = 1

ST_NO_SESSIONS = 0x8001
ST_SESSIONS = 0x8002
CC_NV_UNDEFINE_SPACE = 0x122
CC_NV_DEFINE_SPACE = 0x12A
CC_NV_WRITE = 0x137
CC_NV_READ = 0x14E
CC_GET_CAPABILITY = 0x17A
CC_AWS_NSM_REQUEST = 0x20000001
CC_SET_LOCALITY = 0x20001000
CAP_TPM_PROPERTIES = 6
PT_NV_INDEX_MAX = 0x117
PT_MAX_CAP_BUFFER = 0x12E
PT_VAR = 0x200
RC_NV_DEFINED = 0x14C

# What a NitroTPM holds; swtpm holds 2048 bytes.
NV_INDEX_MAX = 8192

nv_indices = {}


def error(rc):
    return struct.pack(">HII", ST_NO_SESSIONS, 10, rc)


def success(attributes, parameters=b""):
    # Acknowledges a password session: no nonce, no HMAC.
    body = struct.pack(">I", len(parameters)) + parameters
    body += struct.pack(">HBH", 0, attributes, 0)
    return struct.pack(">HII", ST_SESSIONS, 10 + len(body), 0) + body


def parse(command, handle_count):
    """Splits a command into its handles, its session's attributes and its
    parameters."""
    handles = struct.unpack_from(f">{handle_count}I", command, 10)
    start = 10 + 4 * handle_count
    (auth_size,) = struct.unpack_from(">I", command, start)
    end = start + 4 + auth_size
    (nonce_size,) = struct.unpack_from(">H", command, start + 8)
    attributes = command[start + 10 + nonce_size]
    return handles, attributes, command[end:]


def attest(request):
    """An attestation document shaped like a NitroTPM's, but not signed."""
    attestation = request["Attestation"]
    payload = {
        "module_id": "fake-nitrotpm",
        "digest": "SHA384",
        "timestamp": int(time.time() * 1000),
        "nitrotpm_pcrs": {},
        "public_key": attestation["public_key"],
        "user_data": attestation["user_data"],
        "nonce": attestation["nonce"],
    }
    protected = cbor2.dumps({1: -35})
    document = cbor2.dumps([protected, {}, cbor2.dumps(payload), b""])
    return cbor2.dumps({"Attestation": {"document": document}})


def define_space(command):
    _, attributes, parameters = parse(command, 1)
    (auth_size,) = struct.unpack_from(">H", parameters)
    public = parameters[2 + auth_size + 2:]
    (index,) = struct.unpack_from(">I", public)
    (policy_size,) = struct.unpack_from(">H", public, 10)
    (size,) = struct.unpack_from(">H", public, 12 + policy_size)
    if index in nv_indices:
        return error(RC_NV_DEFINED)
    nv_indices[index] = bytearray(size)
    return success(attributes)


def on_index(cc, command):
    """Handles a command on one of the NV indices defined here, or returns
    None for any other."""
    (_, index), attributes, parameters = parse(command, 2)
    data = nv_indices.get(index)
    if data is None:
        return None

    if cc == CC_NV_UNDEFINE_SPACE:
        del nv_indices[index]
        return success(attributes)

    if cc == CC_NV_WRITE:
        (size,) = struct.unpack_from(">H", parameters)
        (offset,) = struct.unpack_from(">H", parameters, 2 + size)
        data[offset:offset + size] = parameters[2:2 + size]
        return success(attributes)

    if cc == CC_NV_READ:
        size, offset = struct.unpack_from(">HH", parameters)
        chunk = bytes(data[offset:offset + size])
        return success(attributes, struct.pack(">H", len(chunk)) + chunk)

    # The request is in the index, and the response replaces it there.
    response = attest(cbor2.CBORDecoder(io.BytesIO(data)).decode())
    data[:len(response)] = response
    return success(attributes)


def forward(command, swtpm):
    swtpm.sendall(command)
    header = swtpm.recv(10, socket.MSG_WAITALL)
    (size,) = struct.unpack_from(">I", header, 2)
    return header + swtpm.recv(size - 10, socket.MSG_WAITALL)


def like_nitrotpm(command, response):
    """Reports the properties as a NitroTPM does: NV indices as large as its
    own, and none of the fixed properties newer than TPM2_PT_MAX_CAP_BUFFER,
    which tss-esapi refuses."""
    (capability,) = struct.unpack_from(">I", command, 10)
    (rc,) = struct.unpack_from(">I", response, 6)
    if capability != CAP_TPM_PROPERTIES or rc != 0:
        return response
    (count,) = struct.unpack_from(">I", response, 15)
    properties = []
    for offset in range(19, 19 + 8 * count, 8):
        tag, value = struct.unpack_from(">II", response, offset)
        if tag == PT_NV_INDEX_MAX:
            value = NV_INDEX_MAX
        if not PT_MAX_CAP_BUFFER < tag < PT_VAR:
            properties.append(struct.pack(">II", tag, value))
    body = response[10:15] + struct.pack(">I", len(properties))
    body += b"".join(properties)
    return struct.pack(">HII", ST_NO_SESSIONS, 10 + len(body), 0) + body


def handle(command, swtpm):
    (cc,) = struct.unpack_from(">I", command, 6)

    # Sent by the vTPM proxy driver itself.
    if cc == CC_SET_LOCALITY:
        return struct.pack(">HII", ST_NO_SESSIONS, 10, 0)

    if cc == CC_NV_DEFINE_SPACE:
        return define_space(command)

    if cc in (
        CC_NV_UNDEFINE_SPACE,
        CC_NV_WRITE,
        CC_NV_READ,
        CC_AWS_NSM_REQUEST,
    ):
        response = on_index(cc, command)
        if response is not None:
            return response

    response = forward(command, swtpm)
    if cc == CC_GET_CAPABILITY:
        return like_nitrotpm(command, response)
    return response


def serve(proxy, swtpm):
    while True:
        command = os.read(proxy, 4096)
        os.write(proxy, handle(command, swtpm))


swtpm_process = subprocess.Popen(
    [
        *(SWTPM, "socket", "--tpm2"),
        *("--tpmstate", "dir=/var/lib/fake-nitrotpm"),
        *("--server", f"type=unixio,path={SWTPM_SOCKET}"),
        *("--ctrl", "type=unixio,path=/run/fake-nitrotpm/ctrl.sock"),
        *("--flags", "not-need-init,startup-clear"),
    ]
)

swtpm = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
for _ in range(100):
    try:
        swtpm.connect(SWTPM_SOCKET)
        break
    except (FileNotFoundError, ConnectionRefusedError):
        time.sleep(0.1)
else:
    sys.exit("swtpm did not come up")

new_dev = bytearray(struct.pack("=5I", VTPM_PROXY_FLAG_TPM2, 0, 0, 0, 0))
vtpmx = os.open("/dev/vtpmx", os.O_RDWR)
fcntl.ioctl(vtpmx, VTPM_PROXY_IOC_NEW_DEV, new_dev)
os.close(vtpmx)
_, tpm_number, proxy, _, _ = struct.unpack("=5I", new_dev)

threading.Thread(target=serve, args=(proxy, swtpm), daemon=True).start()

while not os.path.exists(f"/dev/tpmrm{tpm_number}"):
    time.sleep(0.1)

notify = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
notify.connect(os.environ["NOTIFY_SOCKET"].replace("@", "\0", 1))
notify.sendall(b"READY=1")

swtpm_process.wait()

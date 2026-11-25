import base64
import http.server
import json
import os
import socket
import subprocess

import cbor2

KEY_ID = os.environ["KEY_ID"]
CIPHERTEXT = base64.b64decode(os.environ["CIPHERTEXT"])
PLAINTEXT_FILE = os.environ["PLAINTEXT_FILE"]


class Refusal(Exception):
    pass


def openssl(arguments):
    subprocess.run(["openssl", *arguments.split()], check=True)


def envelope(public_key):
    """Encrypts the plaintext to the public key in CMS, as KMS does."""
    with open("recipient.der", "wb") as f:
        f.write(public_key)
    openssl("pkey -pubin -inform DER -in recipient.der -out recipient.pem")
    openssl(
        "x509 -new -subj /CN=recipient -key issuer.pem"
        " -force_pubkey recipient.pem -out recipient.crt"
    )
    openssl(
        f"cms -encrypt -binary -aes-256-cbc -in {PLAINTEXT_FILE}"
        " -recip recipient.crt"
        " -keyopt rsa_padding_mode:oaep -keyopt rsa_oaep_md:sha256"
        " -outform DER -out envelope.der"
    )
    with open("envelope.der", "rb") as f:
        return f.read()


def decrypt(request):
    if request.get("KeyId") != KEY_ID:
        raise Refusal("IncorrectKeyException", f"not {KEY_ID}")
    recipient = request.get("Recipient") or {}
    if recipient.get("KeyEncryptionAlgorithm") != "RSAES_OAEP_SHA_256":
        raise Refusal(
            "AccessDeniedException", "the key policy demands an attestation"
        )
    if base64.b64decode(request["CiphertextBlob"]) != CIPHERTEXT:
        raise Refusal("InvalidCiphertextException", "not of this key")
    document = cbor2.loads(base64.b64decode(recipient["AttestationDocument"]))
    public_key = cbor2.loads(document[2])["public_key"]
    for_recipient = base64.b64encode(envelope(public_key)).decode()
    return {
        "KeyId": KEY_ID,
        "CiphertextForRecipient": for_recipient,
        "EncryptionAlgorithm": "SYMMETRIC_DEFAULT",
    }


class Handler(http.server.BaseHTTPRequestHandler):
    def reply(self, status, body):
        body = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/x-amz-json-1.1")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        length = int(self.headers["Content-Length"])
        request = json.loads(self.rfile.read(length))
        if self.headers["X-Amz-Target"] != "TrentService.Decrypt":
            self.reply(400, {"__type": "UnknownOperationException"})
            return
        try:
            self.reply(200, decrypt(request))
        except Refusal as refusal:
            kind, message = refusal.args
            self.reply(400, {"__type": kind, "message": message})


openssl(
    "genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out issuer.pem"
)

server = http.server.HTTPServer(("", 0), Handler, bind_and_activate=False)
server.socket = socket.socket(fileno=3)
server.serve_forever()

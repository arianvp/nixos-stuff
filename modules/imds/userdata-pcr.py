"""Usage: imds-userdata-pcr BANK VALUE USER-DATA

Prints the value of a PCR of the bank BANK (sha256, sha384, ...) that holds
VALUE (hex) once systemd has measured the user data in the file USER-DATA into
it, as systemd's pcrextend_imds_userdata_word() describes it."""

import base64
import hashlib
import sys

if len(sys.argv) != 4:
    sys.exit(__doc__)
bank, value, path = sys.argv[1:]

with open(path, "rb") as f:
    data = f.read()

word = "imds-userdata:{}:{}".format(
    hashlib.sha256(data).hexdigest(),
    base64.b64encode(data[:256]).decode(),
)
event = hashlib.new(bank, word.encode()).digest()
print(hashlib.new(bank, bytes.fromhex(value) + event).hexdigest())

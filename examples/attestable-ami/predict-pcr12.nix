# Predicts PCR 12 for a given user data file. systemd-imds measures the user
# data into PCR 12 before importing credentials from it, so a key policy that
# binds PCR 12 binds the exact user data, too. It extends the value `pcrs`
# predicts for PCR 12 once the initrd is done.
{ writers, pcrs }:
writers.writePython3Bin "predict-pcr12" { flakeIgnore = [ "E501" ]; } ''
  import base64
  import hashlib
  import json
  import sys

  with open("${pcrs}") as f:
      pcr12 = bytes.fromhex(json.load(f)["Measurements"]["PCR12"])

  # systemd's pcrextend_imds_userdata_word()
  data = open(sys.argv[1], "rb").read()
  word = "imds-userdata:{}:{}".format(
      hashlib.sha256(data).hexdigest(),
      base64.b64encode(data[:256]).decode(),
  )

  event = hashlib.sha384(word.encode()).digest()
  print(hashlib.sha384(pcr12 + event).hexdigest())
''

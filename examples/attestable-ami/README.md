# Attestable AMI

An [attestable AMI](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/attestable-ami.html)
built from nixpkgs alone, following
[aws/nitrotpm-attestation-samples](https://github.com/aws/nitrotpm-attestation-samples/tree/main/nix).

The example is a composition: `configuration.nix` puts the appliance together
from the modules in [`../../modules`](../../modules), each of which does one
thing and has a VM test of its own next to it:

- `appliance.nix`: a sealed system with no shell, no logins and a tmpfs root.
- `single-uki.nix`, added as the image variant `attestable-ami`: the Nix store
  as erofs under dm-verity (`verity-store.nix`), and an ESP with a single UKI
  whose command line pins the store's root hash. The firmware measures the UKI
  into PCR4, so PCR4 commits to the entire system.
- `measured-boot.nix`, in the same image variant: systemd measures the boot
  phases into PCR11, after the UKI's sections, and `system.build.pcr11`
  predicts PCR11 once the system reached `ready`.
- `secure-boot.nix`, in the same image variant: Secure Boot without a signing
  key. db holds the UKI's Authenticode hash, so the firmware boots exactly
  this UKI, and the platform key is a certificate nobody has the private key
  of, so nobody can change db. PCR7 commits to those variables.
- `module-signing.nix`, `lockdown.nix` and `ipe.nix`: a kernel that only loads
  the system's own modules, that not even root can modify or read, and that
  only runs code from the initramfs and the verified store.
- `boot-state.nix`: prints the measured PCRs and the kernel's security state
  to the console.
- `ec2.nix`: serial console and EBS settings.
- `imds`: imports credentials from the instance's user data, and measures
  the user data into PCR12 first.
- `nitrotpm.nix`: `system.build.pcrs`, the PCR values NitroTPM will report
  once the initrd has sealed PCR4, PCR7 and PCR12 with the `os-separator`, and
  `system.build.predict-pcr12`, the PCR12 that a given user data file results
  in.
  It includes PCR11, so KMS only releases secrets once the system reached
  `ready`, and `kms-decrypt` waits for that.
- `kms-decrypt` and `tls-identity.nix`: decrypt secrets, and a TLS key that
  nginx serves with, that KMS only releases to an instance with those PCRs.
- `nitro-sandbox`: launches the Nitro Sandbox of `sandbox.nix`, which
  `nitro-sandbox/guest.nix` turns into a kernel, an initrd, a command line and
  a read-only drive with the verity store. It also replaces the appliance's
  kernel with Linux 6.18.65 and AWS's extension of the Nitro Enclaves driver,
  from Amazon Linux 2023's kernel package, so that is the kernel PCR4 commits
  to.

What remains here is specific to the example:

- `kms-key-arn.txt`: the KMS key the secrets are encrypted with.
- `sandbox.nix`: the sandbox, see below.
- `create-ami.nix`: uploads the image with coldsnap and registers it with
  NitroTPM support and the Secure Boot variables.

The modules' tests check each feature on its own. The example's tests in
`tests/` check the appliance as a whole, booting the image byte for byte as it
would be uploaded, under OVMF with a software TPM and a stand-in for IMDS:

- `measured-boot.nix`: the firmware and systemd measure exactly the predicted
  PCRs, lockdown and IPE are on, and the image serves TLS with the certificate
  from the user data. Only the KMS requests themselves need a real NitroTPM.
- `user-data.nix`: other user data than the key policy was written for shows
  in PCR12.
- `sandbox.nix`: the sandbox the appliance launches boots and greets its
  parent.

## Usage

```console
$ nix build .#attestable-ami-pcrs && cat result
$ nix build .#checks.x86_64-linux.attestable-ami-measured-boot  # boot the image and compare the measured PCRs
$ nix run .#attestable-ami-create-ami  # upload with coldsnap, register with NitroTPM; prints the AMI ID
```

Run them from the root of the repository. The image is built for the system
Nix runs on: `x86_64-linux` for Intel and AMD instances, `aarch64-linux` for
Graviton, which also names the checks.

The serial console (`aws ec2 get-console-output`) shows the PCRs the instance
actually measured, for comparison with the key policy.

`nix run .#attestable-ami-e2e` tests the example end to end on EC2 with the
AWS credentials in the environment: it creates a KMS key that only the image
can decrypt with, uploads the image, and checks that the instance measures
the predicted PCRs, that lockdown and IPE are on, that KMS releases a secret
and a TLS key to it but not to the same image with other user data, and that
it spawns a Nitro Sandbox. It removes everything it created again, except for
the key, which KMS deletes after 7 days, and leaves the instances' consoles in
a temporary directory. `KEEP=1` keeps everything for inspection. It launches
an m7i.xlarge or, on `aarch64-linux`, an m7g.xlarge; `INSTANCE_TYPE` picks
another.

## Bringing a secret

The user data isn't part of the image, so whoever launches the AMI chooses it.
It must therefore not choose the KMS key: the operator could start this
genuine image against a key and ciphertext of their own. The key's ARN is a
build input instead, which means the key comes first:

1. Create the key with a policy that lets you encrypt and change its policy,
   but not decrypt, and put its ARN in `kms-key-arn.txt`.
2. Encrypt the secret into the user data, as a credential named `kms.<name>`
   for each of `services.kms-decrypt.secrets`:

   ```console
   $ aws kms encrypt --key-id "$(cat kms-key-arn.txt)" --plaintext fileb://secret \
       --query CiphertextBlob --output text \
     | jq -R '{"systemd.credentials": [{name: "kms.example", text: .}]}' > user-data.json
   ```

3. Allow `kms:Decrypt` only for this image and this user data:

   ```console
   $ nix build .#attestable-ami-pcrs && cat result
   $ nix run .#attestable-ami-predict-pcr12 -- user-data.json
   ```

   ```json
   "Condition": {
     "StringEqualsIgnoreCase": {
       "kms:RecipientAttestation:NitroTPMPCR4": "<PCR4>",
       "kms:RecipientAttestation:NitroTPMPCR7": "<PCR7>",
       "kms:RecipientAttestation:NitroTPMPCR12": "<PCR12>"
     }
   }
   ```

4. Launch the AMI with `--user-data file://user-data.json`. The secret ends up
   in `/run/kms-decrypt/example`, from where services load it with
   `LoadCredential=`.

PCR7 must be bound: with Secure Boot off, systemd-stub accepts a command line
from the boot entry
([GHSA-xrv8-2pf5-f3q7](https://github.com/aws/nitrotpm-attestation-samples/security/advisories/GHSA-xrv8-2pf5-f3q7)),
and only PCR7 shows that Secure Boot is on with this image's variables.

PCR12 must be bound too: systemd measures the user data into it before
importing credentials from it. Binding PCR12 therefore binds the exact user
data as well, and changing the user data means updating the policy.

## A TLS identity only the image holds

KMS can't sign on behalf of an attested instance, but it can create a key pair
whose private half nobody sees except an attested instance:

1. Have KMS create the key pair. You get the public key, and the private key
   encrypted under the pinned key:

   ```console
   $ aws kms generate-data-key-pair-without-plaintext --key-id "$(cat kms-key-arn.txt)" \
       --key-pair-spec ECC_NIST_P256 > key-pair.json
   $ jq -r .PublicKey key-pair.json | base64 -d | openssl pkey -pubin -inform DER -out key.pub
   ```

2. Certify the public key with your CA. There is no CSR, as nobody can sign
   one:

   ```console
   $ echo subjectAltName=DNS:appliance.example.com > extensions
   $ openssl x509 -new -force_pubkey key.pub -subj /CN=appliance.example.com \
       -extfile extensions -CA ca.pem -CAkey ca.key -out cert.pem
   ```

3. Put the encrypted private key and the certificate in the user data, next to
   any other secrets, then bind the key policy to it as above:

   ```console
   $ jq -n --rawfile certificate cert.pem --slurpfile pair key-pair.json \
       '{"systemd.credentials": [
          {name: "kms.tls-identity", text: $pair[0].PrivateKeyCiphertextBlob},
          {name: "tls-identity.certificate", text: $certificate}
        ]}' > user-data.json
   ```

The image decrypts the private key at boot, and nginx serves HTTPS with it.
Clients only need to trust your CA: it certified a key that KMS only releases
to this image, so whoever answers with it runs this image.

## Nitro Sandboxes

A [Nitro Sandbox](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/amazon-ec2-nitro-sandboxes.html)
is a lightweight VM that the Nitro hypervisor runs next to its parent
instance, not nested inside it. The attested image is the parent.
`sandbox.nix` is its guest, a sealed NixOS built from the same modules
and laid out like AWS's own sandbox guest. A sandbox boots a kernel, an initrd
and a command line, and measures those three only. It gets the system from a
read-only drive, the verity store, whose root hash is on the measured command
line. Its workload greets the parent over vsock and powers the sandbox off.

On EC2, launch the AMI with enclaves enabled on an instance type that supports
Nitro Sandboxes, which excludes flex instances, instances with nested
virtualization and instances with fewer than 4 vCPUs:

```console
$ aws ec2 run-instances --image-id "$ami" --instance-type m7i.xlarge \
    --enclave-options Enabled=true …
$ aws ec2 get-console-output --instance-id … --latest --output text | grep Hello
```

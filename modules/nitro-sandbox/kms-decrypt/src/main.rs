//! Decrypts a ciphertext with a KMS key whose policy only releases it to this
//! Nitro Sandbox, as `nitro-tpm-kms-decrypt` does for a NitroTPM, and prints
//! the plaintext.
//!
//! The request carries an attestation document of the sandbox's NSM with the
//! public half of a new RSA key, to which KMS encrypts the plaintext. The
//! sandbox makes the request itself, over TLS that ends here: the parent
//! instance carries the traffic, and anyone may encrypt to the key in the
//! document, so an answer the parent passed on could be one it made up.
//!
//! Usage: nitro-sandbox-kms-decrypt --key-id KEY --ciphertext-file FILE

use std::error::Error;
use std::io::Write;
use std::process::exit;

use aws_nitro_enclaves_nsm_api::api::{Request, Response};
use aws_nitro_enclaves_nsm_api::driver::{nsm_exit, nsm_init, nsm_process_request};
use aws_sdk_kms::error::DisplayErrorContext;
use aws_sdk_kms::primitives::Blob;
use aws_sdk_kms::types::{KeyEncryptionMechanism, RecipientInfo};
use base64ct::{Base64, Encoding};
use openssl::cms::CmsContentInfo;
use openssl::pkey::PKey;
use openssl::rsa::Rsa;
use serde_bytes::ByteBuf;

#[tokio::main(flavor = "current_thread")]
async fn main() {
    let args: Vec<String> = std::env::args().collect();
    let [_, key_flag, key_id, file_flag, ciphertext_file] = &args[..] else {
        usage()
    };
    if key_flag != "--key-id" || file_flag != "--ciphertext-file" {
        usage()
    }
    if let Err(error) = run(key_id, ciphertext_file).await {
        eprintln!("nitro-sandbox-kms-decrypt: {error}");
        exit(1);
    }
}

fn usage() -> ! {
    eprintln!("usage: nitro-sandbox-kms-decrypt --key-id KEY --ciphertext-file FILE");
    exit(2);
}

async fn run(key_id: &str, ciphertext_file: &str) -> Result<(), Box<dyn Error>> {
    let ciphertext = Base64::decode_vec(std::fs::read_to_string(ciphertext_file)?.trim())?;
    let private_key = PKey::from_rsa(Rsa::generate(2048)?)?;
    let document = attest(private_key.public_key_to_der()?)?;

    let config = aws_config::load_defaults(aws_config::BehaviorVersion::latest()).await;
    let response = aws_sdk_kms::Client::new(&config)
        .decrypt()
        // KMS refuses a ciphertext of any other key, so a ciphertext of the
        // parent's choosing can't make up the secret either.
        .key_id(key_id)
        .ciphertext_blob(Blob::new(ciphertext))
        .recipient(
            RecipientInfo::builder()
                .key_encryption_algorithm(KeyEncryptionMechanism::RsaesOaepSha256)
                .attestation_document(Blob::new(document))
                .build(),
        )
        .send()
        .await
        .map_err(|error| DisplayErrorContext(error).to_string())?;
    let envelope = response
        .ciphertext_for_recipient()
        .ok_or("KMS returned no ciphertext for the sandbox")?;
    let plaintext =
        CmsContentInfo::from_der(envelope.as_ref())?.decrypt_without_cert_check(&private_key)?;
    std::io::stdout().write_all(&plaintext)?;
    Ok(())
}

fn attest(public_key: Vec<u8>) -> Result<Vec<u8>, Box<dyn Error>> {
    let nsm = nsm_init();
    if nsm < 0 {
        return Err("cannot open /dev/nsm".into());
    }
    let response = nsm_process_request(
        nsm,
        Request::Attestation {
            user_data: None,
            nonce: None,
            public_key: Some(ByteBuf::from(public_key)),
        },
    );
    nsm_exit(nsm);
    match response {
        Response::Attestation { document } => Ok(document),
        other => Err(format!("the NSM refused an attestation document: {other:?}").into()),
    }
}

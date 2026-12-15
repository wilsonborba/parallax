use openssl::asn1::Asn1Time;
use openssl::bn::{BigNum, MsbOption};
use openssl::ec::{EcGroup, EcKey};
use openssl::hash::MessageDigest;
use openssl::nid::Nid;
use openssl::pkey::PKey;
use openssl::ssl::{SslAcceptor, SslMethod, SslVersion};
use openssl::x509::{X509, X509NameBuilder};

pub fn create_identity() -> Result<(SslAcceptor, String), String> {
    fn make() -> Result<(SslAcceptor, String), openssl::error::ErrorStack> {
        let group = EcGroup::from_curve_name(Nid::X9_62_PRIME256V1)?;
        let key = PKey::from_ec_key(EcKey::generate(&group)?)?;
        let mut name = X509NameBuilder::new()?;
        name.append_entry_by_text("CN", "Parallax")?;
        let name = name.build();
        let mut serial = BigNum::new()?;
        serial.rand(128, MsbOption::MAYBE_ZERO, false)?;
        let serial = serial.to_asn1_integer()?;
        let mut cert = X509::builder()?;
        cert.set_version(2)?;
        cert.set_serial_number(&serial)?;
        cert.set_subject_name(&name)?;
        cert.set_issuer_name(&name)?;
        cert.set_pubkey(&key)?;
        let not_before = Asn1Time::days_from_now(0)?;
        let not_after = Asn1Time::days_from_now(3650)?;
        cert.set_not_before(&not_before)?;
        cert.set_not_after(&not_after)?;
        cert.sign(&key, MessageDigest::sha256())?;
        let cert = cert.build();
        let fingerprint = cert
            .digest(MessageDigest::sha256())?
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect::<String>();
        let mut acceptor = SslAcceptor::mozilla_intermediate_v5(SslMethod::tls_server())?;
        acceptor.set_min_proto_version(Some(SslVersion::TLS1_2))?;
        acceptor.set_private_key(&key)?;
        acceptor.set_certificate(&cert)?;
        acceptor.check_private_key()?;
        Ok((acceptor.build(), fingerprint))
    }
    make().map_err(|e| format!("TLS identity initialization failed: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn identity_valid_for_long_running_daemon_and_rotates_on_restart() {
        let (first, fingerprint) = create_identity().unwrap();
        let (_, next_fingerprint) = create_identity().unwrap();
        assert_ne!(fingerprint, next_fingerprint);
        let cert = first.context().certificate().unwrap();
        let minimum = Asn1Time::days_from_now(365).unwrap();
        assert!(cert.not_after().compare(&minimum).unwrap().is_gt());
    }
}

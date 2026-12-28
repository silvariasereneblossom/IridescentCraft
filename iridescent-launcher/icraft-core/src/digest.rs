//! File digests for downloaded jars.
//!
//! A packwiz metafile names its jar's digest as `hash` + `hash-format`:
//! `sha512` (Modrinth), `sha1` (CurseForge) or `sha256` (the pack's own jars).
//! SHA-1 is written out here because the crate has no dependency for it and a
//! download check against a published digest is all it is used for. It is not
//! collision resistant; do not use it for anything else.

use anyhow::{anyhow, bail, Result};
use sha2::{Digest, Sha256, Sha512};
use std::io::Read;
use std::path::Path;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Algorithm { Sha1, Sha256, Sha512 }

/// The digest a file must have.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Expected {
    pub algorithm: Algorithm,
    /// Lowercase hex.
    pub hex: String,
}

impl Expected {
    /// `None` when there is nothing to check against: no hash, a format this
    /// launcher cannot compute (`murmur2`), or a value that is not a digest of
    /// that format. The caller then has only the size to go by.
    pub fn parse(format: &str, hex: &str) -> Option<Self> {
        let (algorithm, len) = match format.trim().to_ascii_lowercase().as_str() {
            "sha1" => (Algorithm::Sha1, 40),
            "sha256" => (Algorithm::Sha256, 64),
            "sha512" => (Algorithm::Sha512, 128),
            _ => return None,
        };
        let hex = hex.trim().to_ascii_lowercase();
        (hex.len() == len && hex.bytes().all(|b| b.is_ascii_hexdigit())).then_some(Self { algorithm, hex })
    }

    /// `Ok` when `path` has this digest.
    pub fn check(&self, path: &Path) -> Result<()> {
        let got = hash_file(path, self.algorithm).map_err(|e| anyhow!("hash {}: {e}", path.display()))?;
        if got != self.hex {
            bail!("{:?} is {}.., the metafile says {}..", self.algorithm, &got[..16], &self.hex[..16]);
        }
        Ok(())
    }
}

/// Lowercase hex digest of a file, streamed.
pub fn hash_file(path: &Path, algorithm: Algorithm) -> std::io::Result<String> {
    let mut f = std::fs::File::open(path)?;
    let mut feed = |sink: &mut dyn FnMut(&[u8])| -> std::io::Result<()> {
        let mut buf = [0u8; 64 * 1024];
        loop {
            let n = f.read(&mut buf)?;
            if n == 0 { return Ok(()); }
            sink(&buf[..n]);
        }
    };
    Ok(match algorithm {
        Algorithm::Sha1 => { let mut h = Sha1::new(); feed(&mut |b| h.update(b))?; hex(&h.finish()) }
        Algorithm::Sha256 => { let mut h = Sha256::new(); feed(&mut |b| h.update(b))?; hex(&h.finalize()) }
        Algorithm::Sha512 => { let mut h = Sha512::new(); feed(&mut |b| h.update(b))?; hex(&h.finalize()) }
    })
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// SHA-1 (FIPS 180-4).
struct Sha1 { state: [u32; 5], block: [u8; 64], filled: usize, bytes: u64 }

impl Sha1 {
    fn new() -> Self {
        Self { state: [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0], block: [0; 64], filled: 0, bytes: 0 }
    }

    fn update(&mut self, mut data: &[u8]) {
        self.bytes += data.len() as u64;
        while !data.is_empty() {
            let n = data.len().min(64 - self.filled);
            self.block[self.filled..self.filled + n].copy_from_slice(&data[..n]);
            self.filled += n;
            data = &data[n..];
            if self.filled == 64 {
                self.compress();
                self.filled = 0;
            }
        }
    }

    fn compress(&mut self) {
        let mut w = [0u32; 80];
        for (i, c) in self.block.chunks_exact(4).enumerate() {
            w[i] = u32::from_be_bytes([c[0], c[1], c[2], c[3]]);
        }
        for i in 16..80 {
            w[i] = (w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]).rotate_left(1);
        }
        let [mut a, mut b, mut c, mut d, mut e] = self.state;
        for (i, &word) in w.iter().enumerate() {
            let (f, k) = match i {
                0..=19 => ((b & c) | (!b & d), 0x5A827999),
                20..=39 => (b ^ c ^ d, 0x6ED9EBA1),
                40..=59 => ((b & c) | (b & d) | (c & d), 0x8F1BBCDC),
                _ => (b ^ c ^ d, 0xCA62C1D6),
            };
            let t = a.rotate_left(5).wrapping_add(f).wrapping_add(e).wrapping_add(k).wrapping_add(word);
            e = d;
            d = c;
            c = b.rotate_left(30);
            b = a;
            a = t;
        }
        for (s, v) in self.state.iter_mut().zip([a, b, c, d, e]) {
            *s = s.wrapping_add(v);
        }
    }

    fn finish(mut self) -> [u8; 20] {
        let bits = self.bytes * 8;
        self.update(&[0x80]);
        while self.filled != 56 {
            self.update(&[0]);
        }
        self.update(&bits.to_be_bytes());
        let mut out = [0u8; 20];
        for (o, s) in out.chunks_exact_mut(4).zip(self.state) {
            o.copy_from_slice(&s.to_be_bytes());
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sha1(data: &[u8]) -> String {
        let mut h = Sha1::new();
        h.update(data);
        hex(&h.finish())
    }

    #[test]
    fn sha1_matches_the_published_vectors() {
        // FIPS 180-4 examples, RFC 3174 and the empty message.
        assert_eq!(sha1(b""), "da39a3ee5e6b4b0d3255bfef95601890afd80709");
        assert_eq!(sha1(b"abc"), "a9993e364706816aba3e25717850c26c9cd0d89d");
        assert_eq!(sha1(b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"), "84983e441c3bd26ebaae4aa1f95129e5e54670f1");
        assert_eq!(sha1(&vec![b'a'; 1_000_000]), "34aa973cd4c4daa4f61eeb2bdbad27316534016f");
    }

    /// Every length around the padding boundary, fed whole and in pieces.
    #[test]
    fn sha1_does_not_depend_on_how_the_data_is_cut() {
        let data: Vec<u8> = (0..200u8).collect();
        for len in 0..data.len() {
            let mut h = Sha1::new();
            for piece in data[..len].chunks(7) { h.update(piece); }
            assert_eq!(hex(&h.finish()), sha1(&data[..len]), "{len}");
        }
    }

    #[test]
    fn only_a_digest_of_a_known_format_is_checked() {
        let sha1_abc = "A9993E364706816ABA3E25717850C26C9CD0D89D";
        assert_eq!(Expected::parse("sha1", sha1_abc).unwrap().hex, sha1_abc.to_lowercase());
        assert_eq!(Expected::parse("murmur2", "123456"), None);
        assert_eq!(Expected::parse("", ""), None);
        assert_eq!(Expected::parse("sha256", sha1_abc), None, "wrong length");
        assert_eq!(Expected::parse("sha1", &"z".repeat(40)), None, "not hex");
    }

    #[test]
    fn a_file_is_checked_with_each_format() {
        let p = std::env::temp_dir().join(format!("icraft-digest-{}", std::process::id()));
        std::fs::write(&p, "abc").unwrap();
        for (format, hex) in [
            ("sha1", "a9993e364706816aba3e25717850c26c9cd0d89d"),
            ("sha256", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
            ("sha512", "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"),
        ] {
            Expected::parse(format, hex).unwrap().check(&p).unwrap();
            let wrong = Expected::parse(format, &"0".repeat(hex.len())).unwrap();
            assert!(wrong.check(&p).is_err(), "{format}");
        }
        let _ = std::fs::remove_file(&p);
    }
}

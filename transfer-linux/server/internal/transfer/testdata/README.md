# Test vectors

- `rclone_names_vectors.json`: existing ImageFind Android interoperability vectors.
- `content_vectors.json`: deterministic XSalsa20-Poly1305 vectors produced independently with libsodium. Plaintext byte `i` is `i % 251`; key bytes are 0–31 and nonce bytes are 255–232.
- `rar5-stored.rar`: 109-byte stored RAR5 interoperability fixture from [libarchive v3.8.1](https://github.com/libarchive/libarchive/blob/v3.8.1/libarchive/test/test_read_format_rar5_stored.rar.uu). Contains only `helloworld.txt` with the literal `hello libarchive test suite!` followed by a newline. Original project licensing: [libarchive COPYING](https://github.com/libarchive/libarchive/blob/v3.8.1/COPYING).

package transfer

import (
	"context"
	"crypto/aes"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base32"
	"encoding/hex"
	"errors"
	"github.com/rfjakob/eme"
	"golang.org/x/crypto/nacl/secretbox"
	"io"
	"os"
	"strings"
)

func EncodeName(name string, key, tweak []byte) (string, error) {
	if e := validateName(name); e != nil {
		return "", e
	}
	if len([]byte(name)) > 143 || len(key) != 32 || len(tweak) != 16 {
		return "", errors.New("文件名过长或名称密钥无效")
	}
	block, e := aes.NewCipher(key)
	if e != nil {
		return "", e
	}
	plain := []byte(name)
	pad := 16 - len(plain)%16
	for i := 0; i < pad; i++ {
		plain = append(plain, byte(pad))
	}
	cipher := eme.Transform(block, tweak, plain, eme.DirectionEncrypt)
	return strings.ToLower(base32.HexEncoding.WithPadding(base32.NoPadding).EncodeToString(cipher)), nil
}
func EncodePath(p string, key, tweak []byte) (string, error) {
	parts := strings.Split(strings.Trim(p, "/"), "/")
	for i, n := range parts {
		v, e := EncodeName(n, key, tweak)
		if e != nil {
			return "", e
		}
		parts[i] = v
	}
	return strings.Join(parts, "/"), nil
}
func blockNonce(nonce []byte, index uint64) ([24]byte, error) {
	var n [24]byte
	if len(nonce) != 24 {
		return n, errors.New("无效 nonce")
	}
	copy(n[:], nonce)
	carry := index
	for i := 0; i < len(n) && carry > 0; i++ {
		v := uint64(n[i]) + (carry & 255)
		n[i] = byte(v)
		carry = (carry >> 8) + (v >> 8)
	}
	return n, nil
}
func EncryptFile(ctx context.Context, source, output, expected string, key, nonce []byte, progress func(int64)) (string, error) {
	if len(key) != 32 || len(nonce) != 24 {
		return "", errors.New("内容密钥或 nonce 无效")
	}
	var k [32]byte
	copy(k[:], key)
	defer func() { clear(k[:]); clear(key) }()
	in, e := os.Open(source)
	if e != nil {
		return "", e
	}
	defer in.Close()
	before, e := in.Stat()
	if e != nil {
		return "", e
	}
	out, e := os.OpenFile(output+".writing", os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0600)
	if e != nil {
		return "", e
	}
	defer out.Close()
	plainHash, cipherHash := sha256.New(), sha256.New()
	writer := io.MultiWriter(out, cipherHash)
	if _, e = writer.Write(append([]byte("RCLONE\x00\x00"), nonce...)); e != nil {
		return "", e
	}
	buffer := make([]byte, 65536)
	var done int64
	for index := uint64(0); ; index++ {
		if e = ctx.Err(); e != nil {
			return "", e
		}
		n, err := io.ReadFull(in, buffer)
		if err == io.EOF {
			break
		}
		if err != nil && err != io.ErrUnexpectedEOF {
			return "", err
		}
		plainHash.Write(buffer[:n])
		iv, _ := blockNonce(nonce, index)
		if _, e = writer.Write(secretbox.Seal(nil, buffer[:n], &iv, &k)); e != nil {
			return "", e
		}
		done += int64(n)
		if progress != nil {
			progress(done)
		}
		if err == io.ErrUnexpectedEOF {
			break
		}
	}
	after, e := in.Stat()
	if e != nil {
		return "", e
	}
	if hex.EncodeToString(plainHash.Sum(nil)) != expected || before.Size() != after.Size() || !before.ModTime().Equal(after.ModTime()) {
		return "", errors.New("来源在加密期间变化，停止上传")
	}
	if e = out.Sync(); e != nil {
		return "", e
	}
	out.Close()
	if e = os.Rename(output+".writing", output); e != nil {
		return "", e
	}
	return hex.EncodeToString(cipherHash.Sum(nil)), nil
}
func randomNonce() []byte {
	b := make([]byte, 24)
	if _, e := rand.Read(b); e != nil {
		panic(e)
	}
	return b
}

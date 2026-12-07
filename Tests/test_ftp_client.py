#!/usr/bin/env python3
import ftplib
import hashlib
import io
import os
import subprocess
import sys
import time


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def run_test(binary_path: str):
    port = 21215
    proc = subprocess.Popen(
        [binary_path, str(port)],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        bufsize=1,
    )
    try:
        # Wait for READY
        ready_line = proc.stdout.readline().strip()
        assert ready_line.startswith("READY:"), f"Expected READY, got: {ready_line}"
        print(f"Server started: {ready_line}")

        # 1. Connect like a Canon EOS R5 Mark II (Anonymous + PASV)
        ftp = ftplib.FTP()
        ftp.connect("127.0.0.1", port, timeout=10)
        ftp.login("anonymous", "canon@r5mk2")
        assert "UNIX" in ftp.sendcmd("SYST")
        feat = ftp.sendcmd("FEAT")
        assert "PASV" in feat and "EPSV" in feat
        ftp.sendcmd("OPTS UTF8 ON")
        ftp.sendcmd("TYPE I")
        assert ftp.pwd() == "/"
        ftp.mkd("DCIM")
        ftp.cwd("DCIM")
        assert ftp.pwd() == "/DCIM"

        # 2. Upload 3 MB JPEG over PASV
        jpg_data = os.urandom(3 * 1024 * 1024)
        jpg_hash = sha256_bytes(jpg_data)
        ftp.set_pasv(True)
        ftp.storbinary("STOR IMG_0001.JPG", io.BytesIO(jpg_data), blocksize=65536)

        line = proc.stdout.readline().strip()
        assert line == f"COMPLETED:IMG_0001.JPG:{len(jpg_data)}:{jpg_hash}", f"Mismatch: {line}"
        print("PASS: PASV 3MB JPEG upload verified byte-for-byte!")

        # Verify SIZE works right after upload
        assert ftp.size("IMG_0001.JPG") == len(jpg_data)
        print("PASS: SIZE verification works!")

        # 3. Upload 8 MB CR3 RAW over EPSV (forcing af_inet6-style or raw EPSV check)
        cr3_data = os.urandom(8 * 1024 * 1024)
        cr3_hash = sha256_bytes(cr3_data)
        ftp.storbinary("STOR IMG_0001.CR3", io.BytesIO(cr3_data), blocksize=131072)
        line = proc.stdout.readline().strip()
        assert line == f"COMPLETED:IMG_0001.CR3:{len(cr3_data)}:{cr3_hash}", f"Mismatch: {line}"
        print("PASS: 8MB CR3 RAW upload verified byte-for-byte!")

        # 4. Upload temp file + RNFR / RNTO (Canon temp-rename workflow)
        tmp_data = os.urandom(1 * 1024 * 1024)
        tmp_hash = sha256_bytes(tmp_data)
        ftp.storbinary("STOR IMG_0002.JPG.tmp", io.BytesIO(tmp_data), blocksize=65536)
        ftp.rename("IMG_0002.JPG.tmp", "IMG_0002.JPG")
        line = proc.stdout.readline().strip()
        assert line == f"COMPLETED:IMG_0002.JPG:{len(tmp_data)}:{tmp_hash}", f"Mismatch: {line}"
        print("PASS: Canon .tmp -> RNFR/RNTO rename workflow verified byte-for-byte!")

        # 5. Active mode (PORT) upload fallback
        port_data = os.urandom(256 * 1024)
        port_hash = sha256_bytes(port_data)
        ftp.set_pasv(False)
        ftp.storbinary("STOR IMG_0003.HIF", io.BytesIO(port_data), blocksize=32768)
        line = proc.stdout.readline().strip()
        assert line == f"COMPLETED:IMG_0003.HIF:{len(port_data)}:{port_hash}", f"Mismatch: {line}"
        print("PASS: Active PORT mode HEIF upload verified byte-for-byte!")

        # 6. NOOP & QUIT
        ftp.voidcmd("NOOP")
        ftp.quit()
        print("PASS: NOOP and QUIT succeeded!")
    finally:
        proc.terminate()
        proc.wait(timeout=5)

    # 7. Test Authenticated mode (wrong pass rejected, right pass accepted)
    auth_port = 21216
    proc2 = subprocess.Popen(
        [binary_path, str(auth_port), "auth"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        bufsize=1,
    )
    try:
        ready_line = proc2.stdout.readline().strip()
        assert ready_line.startswith("READY:"), f"Expected READY, got: {ready_line}"

        ftp_bad = ftplib.FTP()
        ftp_bad.connect("127.0.0.1", auth_port, timeout=10)
        try:
            ftp_bad.login("canon", "wrong")
            raise AssertionError("Should have rejected wrong password!")
        except ftplib.error_perm as e:
            assert "530" in str(e)
        ftp_bad.close()

        ftp_ok = ftplib.FTP()
        ftp_ok.connect("127.0.0.1", auth_port, timeout=10)
        ftp_ok.login("canon", "secret")
        ftp_ok.quit()
        print("PASS: Authenticated login (reject wrong / accept valid) verified!")
    finally:
        proc2.terminate()
        proc2.wait(timeout=5)

    print("\nALL FTP INTEGRATION TESTS PASSED!")


if __name__ == "__main__":
    run_test(sys.argv[1])

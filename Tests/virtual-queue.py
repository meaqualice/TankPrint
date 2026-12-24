"""Private in-memory IPP receiver for the libcups integration test. No forwarding."""
import base64
import hashlib
import http.server
import os
import struct
import subprocess
import sys
import threading
import uuid


def field(tag, name, value):
    key = name.encode()
    return bytes([tag]) + struct.pack(">H", len(key)) + key + struct.pack(">H", len(value)) + value


def decode(data):
    values = {}
    pos = 8
    key = ""
    while pos < len(data):
        tag = data[pos]
        pos += 1
        if tag == 3:
            return values, data[pos:]
        if tag < 16:
            continue
        n = int.from_bytes(data[pos:pos+2], 'big')
        pos += 2
        if n:
            key = data[pos:pos+n].decode()
        pos += n
        n = int.from_bytes(data[pos:pos+2], 'big')
        pos += 2
        values[key] = data[pos:pos+n]
        pos += n
    raise ValueError("missing IPP end-of-attributes")


class Receiver(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def read_body(self):
        if self.headers.get('Transfer-Encoding', '').lower() != 'chunked':
            return self.rfile.read(int(self.headers['Content-Length']))
        body = bytearray()
        while True:
            size = int(self.rfile.readline().split(b';')[0], 16)
            body.extend(self.rfile.read(size))
            assert self.rfile.read(2) == b'\r\n'
            if not size:
                return bytes(body)

    def do_POST(self):
        self.connection.settimeout(6)
        data = self.read_body()
        operation = int.from_bytes(data[2:4], 'big')
        attrs, content = decode(data)
        reply = data[:2] + b'\0\0' + data[4:8] + b'\1'
        reply += field(0x47, 'attributes-charset', b'utf-8')
        reply += field(0x48, 'attributes-natural-language', b'en')
        if operation in (5, 6):
            assert self.path == '/printers/TankPrintLoopback', self.path
        if operation in (11, 0x4002):  # Get-Printer-Attributes / CUPS-Get-Printers
            reply += b'\4' + field(0x42, 'printer-name', b'TankPrintLoopback')
            reply += field(0x45, 'printer-uri-supported',
                           f'ipp://127.0.0.1:{self.server.server_port}/printers/TankPrintLoopback'.encode())
            reply += field(0x23, 'printer-state', struct.pack('>I', 3))
            reply += field(0x22, 'printer-is-accepting-jobs', b'\1')
            reply += field(0x21, 'printer-type', struct.pack('>I', 0))
        elif operation == 10:  # Get-Jobs on the isolated scheduler
            for number, (job, _) in self.server.jobs.items():
                reply += b'\2' + field(0x21, 'job-id', struct.pack('>I', number))
                reply += field(0x42, 'job-name', job['job-name'])
                reply += field(0x23, 'job-state', struct.pack('>I', self.server.states.get(number, 9)))
                reply += field(0x45, 'job-printer-uri',
                               f'ipp://127.0.0.1:{self.server.server_port}/printers/TankPrintLoopback'.encode())
        elif operation == 9:  # Get-Job-Attributes
            number = int(attrs['job-uri'].rsplit(b'/', 1)[-1])
            name = self.server.jobs[number][0]['job-name']
            if number == 112 and self.server.states[number] == 4:
                # Simulate a different detail response after a matched Get-Jobs.
                name = b'Unrelated job'
            reply += b'\2' + field(0x42, 'job-name', name)
            reply += field(0x21, 'job-media-sheets-completed', struct.pack('>I', 6))
        elif operation in (8, 12, 13):  # Cancel/Hold/Release-Job
            number = int.from_bytes(attrs['job-id'], 'big')
            assert self.path == '/printers/TankPrintLoopback' and number == 112
            assert attrs['printer-uri'].endswith(b'/printers/TankPrintLoopback')
            self.server.controls.append(operation)
            self.server.states[number] = {8: 7, 12: 4, 13: 5}[operation]
        elif operation == 5:  # Create-Job
            number = 101 + len(self.server.jobs)
            self.server.jobs[number] = [attrs, None]
            reply += b'\2' + field(0x21, 'job-id', struct.pack('>I', number))
            reply += field(0x45, 'job-uri', f'ipp://127.0.0.1:{self.server.server_port}/jobs/{number}'.encode())
        elif operation == 6:  # Send-Document
            number = int.from_bytes(attrs['job-id'], 'big')
            assert self.server.jobs[number][1] is None
            self.server.jobs[number][1] = content
        else:
            raise ValueError(f'Unexpected IPP operation {operation}')
        reply += b'\3'
        self.send_response(200)
        self.send_header("Content-Type", "application/ipp")
        self.send_header("Content-Length", str(len(reply)))
        self.end_headers()
        self.wfile.write(reply)


def main():
    with http.server.ThreadingHTTPServer(('127.0.0.1', 0), Receiver) as server:
        server.jobs = {}
        server.states = {107: 8, 112: 3}
        server.controls = []
        port = str(server.server_port)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            result = subprocess.run([sys.argv[1], '--virtual-queue', '-interfaceLanguage', 'en'],
                           env=dict(os.environ, CUPS_SERVER='127.0.0.1:' + port, TANKPRINT_TEST_PORT=port),
                           check=True, timeout=45, stdout=subprocess.PIPE, text=True)
        finally:
            server.shutdown()
        assert sorted(server.jobs) == list(range(101, 114))
        assert server.controls == [12, 13, 8]
        payloads = [line.split() for line in result.stdout.splitlines() if line.startswith('payload ')]
        assert len(payloads) == 13, payloads
        for number, (attrs, document) in server.jobs.items():
            digest = base64.b64encode(hashlib.sha256(document).digest()).decode()
            assert payloads[number-101] == ['payload', str({108: 1, 109: 1, 110: 4, 111: 5, 112: 5, 113: 5}.get(number, 6)), digest]
            expected = {'skip-blank-pages': b'\x00', 'copies': struct.pack('>I', 2 if number <= 102 or number >= 112 else 1), 'media': b'iso_a4_210x297mm',
                        'sides': {101: b'two-sided-short-edge', 102: b'two-sided-long-edge'}.get(number, b'one-sided'),
                        'outputorder': b'normal', 'number-up': struct.pack('>I', 1), 'print-quality': struct.pack('>I', 5),
                        'media-type': b'stationery', 'media-source': b'tray-1',
                        'printer-resolution': struct.pack('>IIB', 600, 600, 3),
                        'print-color-mode': b'color', 'print-scaling': b'none'}
            if number >= 112:
                del expected['skip-blank-pages']  # simplex needn't disable blank skipping
            for key, value in expected.items():
                assert attrs.get(key) == value, (number, key, attrs)
            assert document.startswith(b'%PDF') and b'%%EOF' in document[-2048:]
        names = {attrs['job-name'].decode('ascii') for attrs, _ in server.jobs.values()}
        assert len(names) == len(server.jobs)
        for name in names:
            assert name == "TankPrint-" + str(uuid.UUID(name.removeprefix("TankPrint-"))).upper()
        assert all(server.jobs[n][1] != server.jobs[n+1][1] for n in (103, 105))
    print('PASS loopback IPP: libcups both automatic edges and four manual passes plus T12 abort, blank repair and filtered continuation, decoded PDF labels and digests, unique receipt per pass, Get-Jobs/attributes, simplex hold/release/cancel and verified retry')


if __name__ == '__main__':
    main()

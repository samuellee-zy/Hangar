"""Test the production socket's stream framing and slow-reader behavior with large synthetic states."""
from pathlib import Path
import json
import socket
import subprocess
import time

from workspace import ROOT, BUILD, temporary_home, wait


def run():
    swift = (ROOT / "mac/Sources/ControlSocket.swift").read_text() + """
struct LabError: LocalizedError {
  let description: String
  init(_ text: String) { description = text }
  var errorDescription: String? { description }
}
let base = URL(fileURLWithPath:CommandLine.arguments.last!)
try MainActor.assumeIsolated {
  var number = 0
  var received = [Int]()
  let padding = String(repeating: "a", count: 256 * 1024)
  let c = try ControlSocket(directory: base, state: { ["padding": number < 9 ? padding : "", "n": number, "received": received] },
    command: { packet in
      guard let next = packet["n"] as? Int else { throw LabError("Bad fixture") }
      number = next
      received.append(next)
    })
  withExtendedLifetime(c) { RunLoop.main.run(until: Date().addingTimeInterval(30)) }
}
"""
    with temporary_home(False) as home:
        path = home / "control.sock"
        proc = subprocess.Popen(["xcrun", "swift", "-module-cache-path", BUILD/"module-cache", "-", home],
                                stdin=subprocess.PIPE, text=True)
        try:
            proc.stdin.write(swift)
            proc.stdin.close()
            wait(path.is_socket, proc, "socket", 15)
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as slow:
                slow.settimeout(5)
                slow.connect(str(path))
                stream = slow.makefile("rb")
                head = stream.read(500)
                slow.sendall(b'{"type":"command","command":')
                time.sleep(.1)
                slow.sendall(b'{"n":1}}\n')
                for i in range(2, 9):
                    slow.sendall((json.dumps(dict(type="command", command=dict(n=i))) + "\n").encode())
                slow.sendall(b'{"type":"command","command":{}}\n')
                time.sleep(.25)
                with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as fast:
                    fast.settimeout(4)
                    fast.connect(str(path))
                    with fast.makefile("rb") as reader:
                        assert json.loads(reader.readline())["state"]["n"] == 8, "stalled observer blocked a peer"
                first = json.loads(head + stream.readline())
                assert len(first["state"]["padding"]) == 256 * 1024 and first["state"]["n"] == 0
                assert json.loads(stream.readline())["state"]["n"] == 8, "snapshot queue did not coalesce"
                assert json.loads(stream.readline()) == {"type": "error", "error": "Bad fixture"}
                stream.close()
            # A client can disconnect mid-frame. A subsequent connection must get a fresh snapshot.
            for _ in range(4):
                with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as impatient:
                    impatient.settimeout(2)
                    impatient.connect(str(path))
                    assert impatient.recv(8)
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as last:
                last.settimeout(3)
                last.connect(str(path))
                with last.makefile("rb") as reader:
                    assert json.loads(reader.readline())["state"]["n"] == 8
            # Wait for the opening state so the server has accepted the connection.
            # Shortcuts can then send and close while other clients publish changes.
            def received():
                with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as peer:
                    peer.settimeout(3)
                    peer.connect(str(path))
                    with peer.makefile("rb") as stream:
                        return json.loads(stream.readline())["state"]["received"]

            def command(n, padding=0):
                return (json.dumps(dict(type="command", command=dict(n=n, text="a"*padding)))+"\n").encode()

            assert received() == list(range(1, 9))
            for base in range(9, 89, 4):
                for n in range(base, base + 4):
                    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as peer:
                        peer.settimeout(3)
                        peer.connect(str(path))
                        with peer.makefile("rb") as stream:
                            assert json.loads(stream.readline())["type"] == "state"
                        peer.sendall(command(n, 9000 if n % 4 == 0 else 0))
                wait(lambda: len(received()) >= base + 3, proc, "four quick shortcut commands", seconds=2)
                assert sorted(received()) == list(range(1, base + 4)), "Missing or repeated command"
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as peer:
                peer.settimeout(3)
                peer.connect(str(path))
                with peer.makefile("rb") as stream:
                    assert json.loads(stream.readline())["type"] == "state"
                peer.sendall(command(89) + command(90, 10000) + command(91) + command(92)[:-1])
            wait(lambda: len(received()) >= 91, proc, "complete lines before disconnect", seconds=2)
            assert received()[-3:] == [89, 90, 91], "Commands reordered or incomplete line executed"
            print("Large states, backpressure, command framing, rapid shortcuts, disconnect and recovery passed.")
        finally:
            if proc.poll() is None:
                proc.terminate()
            proc.wait(5)


if __name__ == "__main__":
    run()

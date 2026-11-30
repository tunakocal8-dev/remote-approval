#!/usr/bin/env python3
"""Remote Approval Controller - Python Server"""

import os
import sys
import json
import re
import threading
import time
import argparse
import psutil
import requests
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from socket import host

# ===== Configuration =====
PROCESS_NAME = "YourApp.exe"  # <-- Set your target process name here
BASIC_AUTH_USER = "user"      # <-- Basic Auth username
BASIC_AUTH_PASS = "pass"      # <-- Basic Auth password
PIN = "123456"                # <-- PIN for X-Token authentication
LOCAL_STATUS_ENDPOINT = "/status"
LOCAL_APPROVE_ENDPOINT = "/approve"
POLL_INTERVAL = 0.5  # seconds
# =========================


class RemoteApprovalServer:
    def __init__(self, port, pin, process_name, basic_auth_user, basic_auth_pass):
        self.port = port
        self.pin = pin
        self.process_name = process_name
        self.basic_auth_user = basic_auth_user
        self.basic_auth_pass = basic_auth_pass

        # State
        self.pendingApproval = False
        self.autoApprove = False
        self.serviceConnected = False
        self.running = True

        # Threading
        self.server_thread = None
        self.poll_thread = None

    def get_local_ip(self):
        """Get the machine's local IP address."""
        try:
            # Connect to a remote address to determine local IP
            s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            s.connect(("8.8.8.8", 80))
            local_ip = s.getsockname()[0]
            s.close()
            return local_ip
        except Exception:
            return "127.0.0.1"

    def find_process_and_extract_args(self):
        """Find the target process and extract --app-port= and --remoting-auth-token=."""
        app_port = None
        remoting_token = None

        for proc in psutil.process_iter(['name', 'cmdline', 'exe']):
            try:
                if proc.info['name'] and proc.info['name'].lower() == self.process_name.lower():
                    cmdline = proc.info['cmdline']
                    if cmdline:
                        cmdline_str = ' '.join(cmdline)
                        # Extract --app-port=
                        port_match = re.search(r'--app-port=(\d+)', cmdline_str)
                        if port_match:
                            app_port = int(port_match.group(1))
                        # Extract --remoting-auth-token=
                        token_match = re.search(r'--remoting-auth-token=(\S+)', cmdline_str)
                        if token_match:
                            remoting_token = token_match.group(1)
                    break
            except (psutil.NoSuchProcess, psutil.AccessDenied, psutil.ZombieProcess):
                continue

        return app_port, remoting_token

    def poll_local_service(self):
        """Poll the local service every POLL_INTERVAL seconds."""
        while self.running:
            try:
                # Basic Auth header
                auth_str = f"{self.basic_auth_user}:{self.basic_auth_pass}"
                b64_auth = base64.b64encode(auth_str.encode()).decode()

                headers = {
                    "Authorization": f"Basic {b64_auth}"
                }

                # Disable SSL verification - we're using http://127.0.0.1
                url = f"http://127.0.0.1:{self.port}{LOCAL_STATUS_ENDPOINT}"
                response = requests.get(url, headers=headers, timeout=2, verify=False)

                if response.status_code == 200:
                    data = response.json()
                    state = data.get("state")
                    player_response = data.get("playerResponse")

                    # Check if approval is pending
                    if state == "InProgress" and player_response == "None":
                        self.pendingApproval = True
                    else:
                        self.pendingApproval = False

                    self.serviceConnected = True
                else:
                    self.serviceConnected = False

            except requests.exceptions.RequestException:
                self.serviceConnected = False
                self.pendingApproval = False
            except Exception:
                self.serviceConnected = False
                self.pendingApproval = False

            time.sleep(POLL_INTERVAL)

    def send_approval_post(self):
        """Send POST request to the local service approval endpoint."""
        try:
            auth_str = f"{self.basic_auth_user}:{self.basic_auth_pass}"
            b64_auth = base64.b64encode(auth_str.encode()).decode()

            headers = {
                "Authorization": f"Basic {b64_auth}",
                "Content-Type": "application/json"
            }

            url = f"http://127.0.0.1:{self.port}{LOCAL_APPROVE_ENDPOINT}"
            response = requests.post(url, headers=headers, timeout=2, verify=False)
            return response.status_code, response.text
        except Exception as e:
            return None, str(e)

    def check_auto_approve_and_act(self):
        """If autoApprove is enabled, automatically send approval POST."""
        if self.autoApprove and self.pendingApproval:
            self.send_approval_post()

    # HTTP Handler
    class RequestHandler(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path == "/status":
                # Check X-Token header
                token = self.headers.get("X-Token", "")
                if token != self.server.pin:
                    self.send_response(401)
                    self.send_header("Content-Type", "application/json")
                    self.end_headers()
                    self.wfile.write(json.dumps({"error": "Unauthorized"}).encode())
                    return

                # Return status
                status = self.server.get_status_json()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(status.encode())
            else:
                self.send_response(404)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(json.dumps({"error": "Not found"}).encode())

        def do_POST(self):
            if self.path == "/approve":
                # Check X-Token header
                token = self.headers.get("X-Token", "")
                if token != self.server.pin:
                    self.send_response(401)
                    self.send_header("Content-Type", "application/json")
                    self.end_headers()
                    self.wfile.write(json.dumps({"error": "Unauthorized"}).encode())
                    return

                # Send approval POST to local service
                status_code, text = self.server.send_approval_post()
                response = json.dumps({"status": status_code, "response": text})
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(response.encode())
            elif self.path == "/auto/on":
                # Check X-Token header
                token = self.headers.get("X-Token", "")
                if token != self.server.pin:
                    self.send_response(401)
                    self.send_header("Content-Type", "application/json")
                    self.end_headers()
                    self.wfile.write(json.dumps({"error": "Unauthorized"}).encode())
                    return

                self.server.autoApprove = True
                status = self.server.get_status_json()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(status.encode())
            elif self.path == "/auto/off":
                # Check X-Token header
                token = self.headers.get("X-Token", "")
                if token != self.server.pin:
                    self.send_response(401)
                    self.send_header("Content-Type", "application/json")
                    self.end_headers()
                    self.wfile.write(json.dumps({"error": "Unauthorized"}).encode()
                    return)

                self.server.autoApprove = False
                status = self.server.get_status_json()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(status.encode())
            else:
                self.send_response(404)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(json.dumps({"error": "Not found"}).encode())

        def log_message(self, format, *args):
            # Suppress default logging for cleaner output
            pass

    def get_status_json(self):
        """Get current status as JSON string."""
        status = {
            "serviceConnected": self.serviceConnected,
            "pendingApproval": self.pendingApproval,
            "autoApprove": self.autoApprove
        }
        return json.dumps(status)

    def handle_request(self, self_proxy):
        """Handle a single HTTP request (used by ThreadingHTTPServer)."""
        pass

    def start_server(self):
        """Start the ThreadingHTTPServer."""
        server_address = ("", self.port)
        httpd = ThreadingHTTPServer(server_address, self.RequestHandler)
        httpd.pin = self.pin
        httpd.server = self
        self.server_thread = threading.Thread(target=httpd.serve_forever, daemon=True)
        self.server_thread.start()
        return httpd

    def start(self):
        """Start the server and all background threads."""
        # Print startup info
        local_ip = self.get_local_ip()
        print(f"\n=== Remote Approval Controller ===")
        print(f"Server running at: http://{local_ip}:{self.port}")
        print(f"PIN: {self.pin}")
        print(f"Target process: {self.process_name}")
        print(f"=================================\n")

        # Start HTTP server
        httpd = self.start_server()

        # Start polling thread
        self.poll_thread = threading.Thread(target=self.poll_local_service, daemon=True)
        self.poll_thread.start()

        # Start auto-approve check in main thread (periodic)
        try:
            while self.running:
                self.check_auto_approve_and_act()
                time.sleep(0.3)
        except KeyboardInterrupt:
            self.running = False
            httpd.shutdown()

    def stop(self):
        """Stop all threads."""
        self.running = False


def main():
    parser = argparse.ArgumentParser(description="Remote Approval Controller Server")
    parser.add_argument("--port", type=int, default=8765, help="Port to listen on (default: 8765)")
    parser.add_argument("--pin", type=str, default=PIN, help="PIN for X-Token auth (default: 123456)")
    parser.add_argument("--process", type=str, default=PROCESS_NAME, help=f"Target process name (default: {PROCESS_NAME})")
    parser.add_argument("--user", type=str, default=BASIC_AUTH_USER, help=f"Basic Auth user (default: {BASIC_AUTH_USER})")
    parser.add_argument("--pass", type=str, default=BASIC_AUTH_PASS, help=f"Basic Auth pass (default: {BASIC_AUTH_PASS})")
    args = parser.parse_args()

    # Override constants from CLI
    global PROCESS_NAME, PIN, BASIC_AUTH_USER, BASIC_AUTH_PASS
    PROCESS_NAME = args.process
    PIN = args.pin
    BASIC_AUTH_USER = args.user
    BASIC_AUTH_PASS = args.pass

    server = RemoteApprovalServer(args.port, PIN, PROCESS_NAME, BASIC_AUTH_USER, BASIC_AUTH_PASS)
    server.start()


if __name__ == "__main__":
    import base64
    main()
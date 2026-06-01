#!/usr/bin/env python3
"""SDR Remote Command CLI — send commands to drones via ZMQ"""

import argparse, json, os, sys, time, zmq

# ── Defaults ──────────────────────────────────────────────────────────────
# Use GATEWAY_MESH_IP to centralise the SDR gateway address (colon-notation for 0.0.0.0 in SUB are also valid).
GATEWAY_MESH_IP = os.environ.get("GATEWAY_MESH_IP", "127.0.0.1")
DEFAULT_ZMQ_PUSH = f"tcp://{GATEWAY_MESH_IP}:5555"
DEFAULT_ZMQ_SUB = f"tcp://{GATEWAY_MESH_IP}:5556"
DEFAULT_TIMEOUT = 30000

# ── Known subcommands (for legacy detection) ──────────────────────────────
SUBCOMMANDS = {"traffic-start", "traffic-stop", "traffic-stats"}


# ── Core: send command, wait for response ─────────────────────────────────
def send_command(target, command, timeout_ms, zmq_push, zmq_sub):
    """Send a shell command to a drone via KCP CMD_REQUEST and wait for response."""
    ctx = zmq.Context()
    push = ctx.socket(zmq.PUSH)
    push.connect(zmq_push)
    sub = ctx.socket(zmq.SUB)
    sub.connect(zmq_sub)
    sub.setsockopt_string(zmq.SUBSCRIBE, "cmd_resp")

    msg_id = f"cmd_{os.getpid()}_{int(time.time() * 1000)}"
    msg = {
        "type": 2,  # CMD_REQUEST
        "id": msg_id,
        "target": target,
        "source": "",
        "payload": {
            "command": command,
            "timeout_ms": timeout_ms,
        },
    }

    push.send_string(json.dumps(msg))
    print(f"[CLI] Sent to {target}: {command}  (id={msg_id})")

    poller = zmq.Poller()
    poller.register(sub, zmq.POLLIN)
    deadline = time.time() + (timeout_ms + 5000) / 1000.0

    while time.time() < deadline:
        remaining_ms = int((deadline - time.time()) * 1000)
        if remaining_ms <= 0:
            break
        events = dict(poller.poll(remaining_ms))
        if sub in events:
            _ = sub.recv_string()  # topic "cmd_resp"
            payload_str = sub.recv_string()  # JSON envelope
            resp = json.loads(payload_str)
            if resp.get("id") != msg_id:
                continue
            payload = resp.get("payload", {})
            print(f"[CLI] Response from {resp.get('source', '?')}:")
            print(f"  Exit code: {payload.get('exit_code')}")
            print(f"  Duration:  {payload.get('duration_ms')}ms")
            if payload.get("timed_out"):
                print("  *** TIMED OUT ***")
            if payload.get("stdout"):
                print(f"  STDOUT:\n{payload['stdout']}")
            if payload.get("stderr"):
                print(f"  STDERR:\n{payload['stderr']}")
            return payload

    print(f"[CLI] Timeout waiting for response (id={msg_id})", file=sys.stderr)
    sys.exit(1)


# ── Shell command builders ───────────────────────────────────────────────


def build_multicast_sender_cmd(args):
    """Build iperf multicast sender command (run directly, -t handles duration)."""
    cmd = (
        f"iperf -c {args.mcast_addr} -u -b {args.pps}pps "
        f"-l {args.packet_size} -t {args.duration} "
        f"-p {args.mcast_port}"
    )
    if args.bind_ip:
        cmd += f" -B {args.bind_ip}"
    cmd += f" > /tmp/mcast_tx.txt 2>&1"
    return cmd


def build_multicast_receiver_cmd(args):
    """Build iperf multicast receiver command (run via script for background)."""
    cmd = (
        f"echo 'iperf -s -u -B {args.mcast_addr} -p {args.mcast_port} "
        f"> /tmp/mcast_rx.txt 2>&1' > /tmp/start_mcast_rx.sh; "
        f"chmod +x /tmp/start_mcast_rx.sh; "
        f"nohup /tmp/start_mcast_rx.sh > /dev/null 2>&1 &"
    )
    return cmd


def build_video_sender_cmd(args):
    """Build GStreamer video sender command."""
    if args.video_type == "cbr":
        bitrate = args.bitrate_bps // 1000  # GStreamer uses kbps
    else:
        bitrate = args.bitrate_bps // 1000  # VBR still sets target

    video_file = args.video_file or f"/tmp/test_{args.resolution}_3min.mp4"

    cmd = (
        f"pkill -9 gst-launch-1.0 2>/dev/null; "
        f"sleep 1; "
        f"nohup gst-launch-1.0 -e rtpbin name=rtpbin latency=50 "
        f"filesrc location={video_file} ! decodebin ! videorate ! "
        f"video/x-raw,framerate=30/1 ! videoconvert ! "
        f"x264enc tune=zerolatency speed-preset=ultrafast bitrate={bitrate} ! "
        f"rtph264pay pt=96 ! rtpbin.send_rtp_sink_0 "
        f"rtpbin.send_rtp_src_0 ! udpsink host={args.receiver_ip} port={args.rtp_port} "
        f"rtpbin.send_rtcp_src_0 ! udpsink host={args.receiver_ip} port={args.rtcp_port} sync=false async=false "
        f"udpsrc port={args.rtcp_port} ! rtpbin.recv_rtcp_sink_0 "
        f"> /tmp/video_tx.log 2>&1 &"
    )
    return cmd


def build_video_receiver_cmd(args):
    """Build GStreamer video receiver command."""
    # Use own mesh IP for RTCP back to sender (sender needs this)
    bind_ip = args.bind_ip or "0.0.0.0"

    cmd = (
        f"pkill -9 gst-launch-1.0 2>/dev/null; "
        f"sleep 1; "
        f"nohup gst-launch-1.0 -e rtpbin name=rtpbin latency=50 "
        f"udpsrc port={args.rtp_port} caps='application/x-rtp,media=video,clock-rate=90000,encoding-name=H264' ! "
        f"rtpbin.recv_rtp_sink_0 rtpbin. ! rtph264depay ! h264parse ! avdec_h264 ! "
        f"videoconvert ! fakesink sync=false "
        f"udpsrc port={args.rtcp_port} ! rtpbin.recv_rtcp_sink_0 "
        f"rtpbin.send_rtcp_src_0 ! udpsink host={args.sender_ip} port={args.rtcp_port} sync=false async=false "
        f"> /tmp/video_rx.log 2>&1 &"
    )
    return cmd


def build_stats_cmd():
    """Build stats collection command."""
    return (
        "echo '=== Multicast (iperf) ==='; "
        "cat /tmp/mcast_rx.txt 2>/dev/null | tail -5 || echo '(no multicast rx stats)'; "
        "cat /tmp/mcast_tx.txt 2>/dev/null | tail -5 || echo '(no multicast tx stats)'; "
        "echo ''; "
        "echo '=== Video (GStreamer) ==='; "
        "tail -20 /tmp/video_tx.log 2>/dev/null || echo '(no video tx log)'; "
        "echo ''; "
        "tail -20 /tmp/video_rx.log 2>/dev/null || echo '(no video rx log)'; "
        "echo ''; "
        "echo '=== Network (bat0) ==='; "
        "ifconfig bat0 2>/dev/null | grep -E 'RX|TX|bytes|packets' || "
        "cat /proc/net/dev 2>/dev/null | grep bat0 || echo '(no bat0 stats)'"
    )


def build_stop_cmd():
    """Build stop-all command."""
    return (
        "pkill -9 -f 'iperf' 2>/dev/null; "
        "pkill -9 gst-launch-1.0 2>/dev/null; "
        "echo 'All traffic generators stopped'"
    )


# ── Subcommand handlers ──────────────────────────────────────────────────


def cmd_traffic_start(args):
    """Handle traffic-start subcommand."""
    if args.type == "multicast":
        if args.role == "sender":
            command = build_multicast_sender_cmd(args)
        else:
            command = build_multicast_receiver_cmd(args)
    elif args.type == "video":
        if args.role == "sender":
            command = build_video_sender_cmd(args)
        else:
            command = build_video_receiver_cmd(args)
    else:
        print(f"Unknown traffic type: {args.type}", file=sys.stderr)
        sys.exit(1)

    send_command(args.target, command, args.timeout, args.zmq_push, args.zmq_sub)


def cmd_traffic_stop(args):
    """Handle traffic-stop subcommand."""
    command = build_stop_cmd()
    send_command(args.target, command, args.timeout, args.zmq_push, args.zmq_sub)


def cmd_traffic_stats(args):
    """Handle traffic-stats subcommand."""
    command = build_stats_cmd()
    send_command(args.target, command, args.timeout, args.zmq_push, args.zmq_sub)


# ── Argument parsing ─────────────────────────────────────────────────────


def add_common_args(parser):
    """Add common ZMQ/timeout arguments to a parser."""
    parser.add_argument(
        "--zmq-push", default=DEFAULT_ZMQ_PUSH, help="Gateway ZMQ PULL endpoint"
    )
    parser.add_argument(
        "--zmq-sub", default=DEFAULT_ZMQ_SUB, help="Gateway ZMQ PUB endpoint"
    )
    parser.add_argument(
        "--timeout",
        type=int,
        default=DEFAULT_TIMEOUT,
        help="Timeout ms (default: 30000)",
    )


def parse_args():
    # Check if any known subcommand is present anywhere in argv
    has_subcommand = any(arg in SUBCOMMANDS for arg in sys.argv[1:])

    if has_subcommand:
        return _parse_subcommand_args()

    # Legacy mode: --target --command
    return _parse_legacy_args()


def _parse_legacy_args():
    parser = argparse.ArgumentParser(
        description="SDR Remote Command CLI (legacy mode)",
        usage="sdr_cli.py --target IP --command CMD [--timeout MS]",
    )
    parser.add_argument("--target", required=True, help="Drone IP (e.g., 10.0.0.101)")
    parser.add_argument("--command", required=True, help="Command to execute")
    parser.add_argument(
        "--timeout",
        type=int,
        default=DEFAULT_TIMEOUT,
        help="Timeout ms (default: 30000)",
    )
    parser.add_argument(
        "--zmq-push", default=DEFAULT_ZMQ_PUSH, help="Gateway ZMQ PULL endpoint"
    )
    parser.add_argument(
        "--zmq-sub", default=DEFAULT_ZMQ_SUB, help="Gateway ZMQ PUB endpoint"
    )
    return parser.parse_args(), "legacy"


def _parse_subcommand_args():
    parser = argparse.ArgumentParser(
        description="SDR Remote Command CLI",
        usage="sdr_cli.py {traffic-start,traffic-stop,traffic-stats} [options]",
    )
    add_common_args(parser)
    subparsers = parser.add_subparsers(dest="subcommand")

    # ── traffic-start ────────────────────────────────────────────────────
    p_start = subparsers.add_parser(
        "traffic-start", help="Start traffic generation on a drone"
    )
    p_start.add_argument("--target", required=True, help="Drone IP to send command to")
    p_start.add_argument(
        "--type", required=True, choices=["multicast", "video"], help="Traffic type"
    )
    p_start.add_argument(
        "--role",
        required=True,
        choices=["sender", "receiver"],
        help="sender or receiver",
    )

    # Multicast params
    p_start.add_argument(
        "--mcast-addr",
        default="224.0.0.1",
        help="Multicast address (default: 224.0.0.1)",
    )
    p_start.add_argument(
        "--mcast-port", type=int, default=5001, help="Multicast port (default: 5001)"
    )
    p_start.add_argument(
        "--pps",
        type=int,
        default=500,
        help="Packets per second for multicast (default: 500)",
    )
    p_start.add_argument(
        "--packet-size",
        type=int,
        default=1000,
        help="Packet size bytes for multicast (default: 1000)",
    )
    p_start.add_argument(
        "--bind-ip", default=None, help="Bind IP for sender (drone's batman IP)"
    )

    # Video params
    p_start.add_argument(
        "--resolution",
        default="720p",
        choices=["720p", "1080p"],
        help="Video resolution (default: 720p)",
    )
    p_start.add_argument(
        "--video-type",
        default="cbr",
        choices=["cbr", "vbr"],
        help="Video encoding type (default: cbr)",
    )
    p_start.add_argument(
        "--bitrate-bps",
        type=int,
        default=2000000,
        help="Video bitrate in bps (default: 2000000 = 2Mbps)",
    )
    p_start.add_argument(
        "--video-file", default=None, help="Path to test video file on drone"
    )
    p_start.add_argument(
        "--receiver-ip", default=None, help="Receiver drone IP (for video sender)"
    )
    p_start.add_argument(
        "--sender-ip",
        default=None,
        help="Sender drone IP (for video receiver, for RTCP)",
    )
    p_start.add_argument(
        "--rtp-port", type=int, default=5000, help="RTP port (default: 5000)"
    )
    p_start.add_argument(
        "--rtcp-port", type=int, default=5001, help="RTCP port (default: 5001)"
    )

    # Common
    p_start.add_argument(
        "--duration",
        type=int,
        default=30,
        help="Test duration in seconds (default: 30)",
    )

    # ── traffic-stop ─────────────────────────────────────────────────────
    p_stop = subparsers.add_parser("traffic-stop", help="Stop all traffic on a drone")
    p_stop.add_argument("--target", required=True, help="Drone IP")

    # ── traffic-stats ────────────────────────────────────────────────────
    p_stats = subparsers.add_parser(
        "traffic-stats", help="Query traffic stats from a drone"
    )
    p_stats.add_argument("--target", required=True, help="Drone IP")

    args = parser.parse_args()
    if not args.subcommand:
        parser.print_help()
        sys.exit(1)
    return args, args.subcommand


# ── Main ──────────────────────────────────────────────────────────────────


def main():
    parsed, mode = parse_args()

    if mode == "legacy":
        send_command(
            parsed.target,
            parsed.command,
            parsed.timeout,
            parsed.zmq_push,
            parsed.zmq_sub,
        )
    elif mode == "traffic-start":
        cmd_traffic_start(parsed)
    elif mode == "traffic-stop":
        cmd_traffic_stop(parsed)
    elif mode == "traffic-stats":
        cmd_traffic_stats(parsed)


if __name__ == "__main__":
    main()

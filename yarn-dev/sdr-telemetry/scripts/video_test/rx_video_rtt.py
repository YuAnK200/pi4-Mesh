#!/usr/bin/env python3

import sys
import gi
import argparse

gi.require_version('Gst', '1.0')
from gi.repository import Gst, GLib

def bus_call(bus, message, loop):
    t = message.type
    if t == Gst.MessageType.EOS:
        sys.stdout.write("End-of-stream\n")
        loop.quit()
    elif t == Gst.MessageType.ERROR:
        err, debug = message.parse_error()
        sys.stderr.write("Error: %s: %s\n" % (err, debug))
        loop.quit()
    return True

def on_pad_added(element, pad):
    # Link the new pad to the depayloader
    string = pad.get_name()
    if string.startswith("recv_rtp_src_"):
        depay = element.get_data("depay")
        sink_pad = depay.get_static_pad("sink")
        if not sink_pad.is_linked():
            pad.link(sink_pad)
            print(f"Linked {string} to depayloader")

class VideoReceiver:
    def __init__(self, port, tx_host, tx_rtcp_port, show_video, video_sink_name=None):
        self.port = port
        self.tx_host = tx_host
        self.tx_rtcp_port = tx_rtcp_port
        self.show_video = show_video
        self.video_sink_name = video_sink_name

        Gst.init(None)

        # RTP/RTCP Ports
        rtp_port = self.port
        rtcp_video_port = self.port + 1

        # Elements
        # rtpbin manages RTP sessions
        # udpsrc for RTP data
        # udpsrc for RTCP data (from TX)
        # udpsink for RTCP data (to TX)
        
        # Pipeline construction
        # RX pipeline:
        # udpsrc (RTP) -> rtpbin.recv_rtp_sink_0
        # rtpbin.recv_rtp_src_0 -> rtph264depay -> avdec_h264 -> autovideosink
        # udpsrc (RTCP) -> rtpbin.recv_rtcp_sink_0
        # rtpbin.send_rtcp_src_0 -> udpsink (RTCP to TX)

        # Default video sink
        video_sink = self.video_sink_name if self.video_sink_name else "autovideosink"
        
        if self.show_video:
            # Use fpsdisplaysink to show FPS and video
            sink_element = f"fpsdisplaysink video-sink=\"{video_sink} sync=false\" sync=false"
        else:
            sink_element = "fakesink sync=false"

        pipeline_str = (
            "rtpbin name=rtpbin latency=50 "
            f"udpsrc port={rtp_port} caps=\"application/x-rtp,media=video,clock-rate=90000,encoding-name=H264,payload=96\" ! rtpbin.recv_rtp_sink_0 "
            f"rtpbin. ! rtph264depay ! h264parse ! avdec_h264 ! videoconvert ! {sink_element} "
            f"udpsrc port={rtcp_video_port} ! rtpbin.recv_rtcp_sink_0 "
            f"rtpbin.send_rtcp_src_0 ! udpsink host={self.tx_host} port={self.tx_rtcp_port} sync=false async=false"
        )

        print(f"Starting pipeline: {pipeline_str}")
        self.pipeline = Gst.parse_launch(pipeline_str)

        # Connect bus
        bus = self.pipeline.get_bus()
        bus.add_signal_watch()
        self.loop = GLib.MainLoop()
        bus.connect("message", bus_call, self.loop)

    def run(self):
        self.pipeline.set_state(Gst.State.PLAYING)
        try:
            self.loop.run()
        except KeyboardInterrupt:
            pass
        finally:
            self.pipeline.set_state(Gst.State.NULL)

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='Video Receiver for RTT Measurement')
    parser.add_argument('--port', type=int, default=5000, help='RTP port to listen on (default: 5000)')
    parser.add_argument('--tx-host', required=True, help='Transmitter IP to send RTCP RR to')
    parser.add_argument('--tx-rtcp-port', type=int, default=5005, help='Transmitter RTCP port (default: 5005)')
    parser.add_argument('--no-display', action='store_true', help='Disable video display (use fakesink)')
    parser.add_argument('--video-sink', default='autovideosink', help='Video sink element (e.g., autovideosink, glimagesink)')
    
    args = parser.parse_args()
    
    rx = VideoReceiver(args.port, args.tx_host, args.tx_rtcp_port, not args.no_display, args.video_sink)
    rx.run()

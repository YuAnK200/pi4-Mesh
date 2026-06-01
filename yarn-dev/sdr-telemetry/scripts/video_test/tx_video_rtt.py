#!/usr/bin/env python3

import sys
import gi
import argparse
import time

gi.require_version('Gst', '1.0')
from gi.repository import Gst, GLib

try:
    gi.require_version('GstRtp', '1.0')
    from gi.repository import GstRtp
except ValueError:
    print("Warning: GstRtp 1.0 not found. RTT stats might fail.")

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

def on_new_pad(element, pad):
    print("New pad '%s' created" % pad.get_name())
    pass

class VideoTransmitter:
    def __init__(self, host, port, rtcp_port, device, bitrate, use_mock=False):
        self.host = host
        self.port = port
        self.rtcp_port = rtcp_port
        self.device = device
        self.bitrate = bitrate
        self.remote_ssrcs = set()
        self.use_mock = use_mock

        # Initialize GStreamer
        Gst.init(None)

        # RTP Video Port
        rtp_port = self.port
        # RTCP Control Port (Video)
        rtcp_video_port = self.port + 1
        
        if self.use_mock:
            print("Using Mock Source (videotestsrc) and Software Encoder (x264enc)")
            # Mock pipeline: videotestsrc -> x264enc -> rtph264pay
            # Note: bitrate is in kbit/s for x264enc? No, bits/s usually, but check property.
            # x264enc bitrate property is kbit/s. v4l2h264enc video_bitrate is bits/s.
            # We'll use 2000 for 2Mbps in kbit/s.
            bitrate_k = self.bitrate // 1000
            
            encoder_str = (
                "videotestsrc pattern=ball ! video/x-raw,width=1280,height=720,framerate=30/1 ! "
                "videoconvert ! x264enc tune=zerolatency speed-preset=ultrafast bitrate=2000 ! "
                "rtph264pay config-interval=1 ! "
                "rtpbin.send_rtp_sink_0 "
            )
        else:
            # Hardware Encoder specific settings for RPi 4 (Fixed for C920 & Memory Issues)
            # 1. v4l2src: Request MJPEG to save USB bandwidth (Raw YUYV fails at high res)
            # 2. jpegdec: Decode MJPEG to raw video
            # 3. videoconvert: Ensure format is I420 (required by v4l2h264enc)
            # 4. v4l2h264enc: Hardware encode
            encoder_str = (
                f"v4l2src device={self.device} ! image/jpeg,width=1280,height=720,framerate=30/1 ! "
                "jpegdec ! videoconvert ! video/x-raw,format=I420 ! "
                f"v4l2h264enc extra-controls=\"controls,video_bitrate={self.bitrate},h264_profile=0,h264_level=10\" ! "
                "video/x-h264,profile=baseline ! "
                "rtph264pay config-interval=1 ! "
                "rtpbin.send_rtp_sink_0 "
            )

        # UDP Sinks for RTP and RTCP
        udp_sinks_str = (
            f"rtpbin.send_rtp_src_0 ! udpsink host={self.host} port={rtp_port} "
            f"rtpbin.send_rtcp_src_0 ! udpsink host={self.host} port={rtcp_video_port} sync=false async=false "
            f"udpsrc port={self.rtcp_port} ! rtpbin.recv_rtcp_sink_0 "
        )

        pipeline_str = f"rtpbin name=rtpbin {encoder_str} {udp_sinks_str}"
        
        print(f"Starting pipeline: {pipeline_str}")
        
        self.pipeline = Gst.parse_launch(pipeline_str)
        
        # Get rtpbin element to attach signals
        self.rtpbin = self.pipeline.get_by_name("rtpbin")
        if not self.rtpbin:
            print("Error: Could not find rtpbin element")
            sys.exit(1)
            
        # Connect signals
        self.rtpbin.connect("on-new-ssrc", self.on_new_ssrc)
        
        # Monitor bus
        bus = self.pipeline.get_bus()
        bus.add_signal_watch()
        self.loop = GLib.MainLoop()
        bus.connect("message", bus_call, self.loop)
        
        # Setup timer to print stats
        GLib.timeout_add(1000, self.print_stats)

    def on_new_ssrc(self, rtpbin, session_id, ssrc):
        if session_id == 0: # Video session
            print(f"New SSRC detected: {ssrc}")
            self.remote_ssrcs.add(ssrc)

    def print_stats(self):
        # Retrieve session 0 (video)
        session = self.rtpbin.emit("get-internal-session", 0)
        if session:
            # Check stats for all known remote SSRCs
            for ssrc in list(self.remote_ssrcs):
                try:
                    # GstRtp.RTPSession has get_source_by_ssrc
                    source = session.get_source_by_ssrc(ssrc)
                    if source:
                        stats = source.get_property("stats")
                        # stats is a GstStructure
                        rtt = stats.get_value("round-trip-time")
                        if rtt > 0:
                            # RTT is in nanoseconds, convert to ms
                            rtt_ms = rtt / 1000000.0
                            print(f"SSRC {ssrc}: RTT = {rtt_ms:.2f} ms")
                            
                            # Also check fraction lost
                            fraction_lost = stats.get_value("fraction-lost")
                            # fraction_lost is 0-255, where 255 is 100%
                            loss_pct = (fraction_lost / 256.0) * 100.0
                            if loss_pct > 0:
                                print(f"SSRC {ssrc}: Packet Loss = {loss_pct:.2f}%")
                except Exception as e:
                    # print(f"Error getting stats for SSRC {ssrc}: {e}")
                    pass
        
        return True

    def run(self):
        self.pipeline.set_state(Gst.State.PLAYING)
        try:
            self.loop.run()
        except KeyboardInterrupt:
            pass
        finally:
            self.pipeline.set_state(Gst.State.NULL)

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='Video Transmitter with RTT Measurement')
    parser.add_argument('--host', required=True, help='Receiver IP address')
    parser.add_argument('--port', type=int, default=5000, help='RTP port (default: 5000)')
    parser.add_argument('--rtcp-port', type=int, default=5005, help='Local port to receive RTCP (default: 5005)')
    parser.add_argument('--device', default='/dev/video0', help='Video device (default: /dev/video0)')
    parser.add_argument('--bitrate', type=int, default=2000000, help='Bitrate in bps (default: 2000000)')
    parser.add_argument('--mock', action='store_true', help='Use mock videotestsrc instead of camera')
    
    args = parser.parse_args()
    
    tx = VideoTransmitter(args.host, args.port, args.rtcp_port, args.device, args.bitrate, args.mock)
    tx.run()

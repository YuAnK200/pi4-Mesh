#!/usr/bin/env python3
import gi
gi.require_version('Gst', '1.0')
gi.require_version('GstRtspServer', '1.0')
from gi.repository import Gst, GstRtspServer, GObject

Gst.init(None)

class TestRtspMediaFactory(GstRtspServer.RTSPMediaFactory):
    def __init__(self):
        super().__init__()
        self.set_launch(
            "( v4l2src device=/dev/video0 ! "
            "video/x-raw,width=1280,height=720,framerate=30/1 ! "
            "videoconvert ! "
            "x264enc tune=zerolatency speed-preset=ultrafast bitrate=2000 ! "
            "rtph264pay name=pay0 pt=96 )"
        )
        self.set_shared(True)

class RTSPServer:
    def __init__(self):
        self.server = GstRtspServer.RTSPServer()
        self.server.set_service("8554")
        
        factory = TestRtspMediaFactory()
        factory.set_shared(True)
        
        mountpoints = self.server.get_mount_points()
        mountpoints.add_factory("/stream", factory)
        
        self.server.attach(None)
        print("RTSP server ready on port 8554")

loop = GObject.MainLoop()
server = RTSPServer()
print("Streaming at rtsp://10.101.129.10:8554/stream")
loop.run()

# Batman Investigation Report

**Date:** 2026-01-21  
**Host:** 10.101.129.130 (root access via SSH)  
**OS:** Linux buildroot 5.10.0-xilinx armv7l  

## Summary
Batman Advanced (B.A.T.M.A.N.) is installed and running on the remote host. The batman_adv kernel module is loaded, and batctl tool is available at /usr/sbin/batctl. A Batman mesh interface is active.

## Installation Status
- **batctl location:** /usr/sbin/batctl  
- **Kernel module:** batman_adv loaded  
- **Dependencies:** libcrc32c, bridge modules loaded  

## Interface Configuration
- **Active interfaces:** eth0 (active)  
- **Mesh interface:** bat0 (4a:7d:cb:c5:36:f4)  
- **Routing algorithm:** BATMAN_IV  

## Network Status
- **Neighbors:** 1 neighbor detected  
  - MAC: 16:83:90:32:4c:6d  
  - Last seen: 0.550s ago  
- **Originators:** 1 originator in mesh  
  - 16:83:90:32:4c:6d (TQ: 255, Nexthop: 16:83:90:32:4c:6d)  
- **Gateways:** None detected  
- **Backbone:** None detected  

## Translation Table
Several entries present, mostly multicast addresses:  
- 33:33:ff:c5:36:f4  
- 4a:7d:cb:c5:36:f4  
- Others (multicast groups)  

## Conclusion
The Batman mesh network is operational with basic connectivity to one neighbor. No gateway or backbone nodes are present, indicating a simple peer-to-peer setup without internet gateway functionality.
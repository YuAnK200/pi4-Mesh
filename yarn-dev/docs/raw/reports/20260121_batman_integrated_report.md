# Batman Investigation Report

**Date:** 2026-01-21  
**Host:** 10.101.129.130 (root access via SSH)  
**OS:** Linux buildroot 5.10.0-xilinx armv7l  

## Executive Summary
Batman Advanced (B.A.T.M.A.N.) is installed and running on the remote host. The batman_adv kernel module is loaded, and batctl tool is available at /usr/sbin/batctl. A Batman mesh interface is active with one neighbor detected. The setup appears to be a basic peer-to-peer mesh network without gateway or backbone functionality.

## Key Findings
- **Installation Status:** Fully installed with kernel module loaded.
- **Network Status:** One active neighbor, basic routing operational.
- **Limitations:** No internet gateways or backbone nodes configured.
- **Overall Health:** Mesh network is functional for local connectivity.

## Detailed Investigation Procedure
This section outlines the step-by-step procedure used to investigate the Batman setup. Each command executed via SSH, its output, and interpretation are detailed below.

### Step 1: Verify SSH Access and System Info
**Command:** `ssh root@10.101.129.130 uname -a`  
**Output:**  
```
Linux buildroot 5.10.0-xilinx #1 SMP PREEMPT Tue Jan 13 16:59:06 CST 2026 armv7l GNU/Linux
```  
**Meaning:** Confirms SSH connection is working and provides system details. The host runs Linux on an ARMv7l architecture with kernel 5.10.0.

### Step 2: Check batctl Installation
**Command:** `ssh root@10.101.129.130 which batctl`  
**Output:**  
```
/usr/sbin/batctl
```  
**Meaning:** batctl is installed at /usr/sbin/batctl, confirming the Batman management tool is available.

### Step 3: Verify Kernel Module Loading
**Command:** `ssh root@10.101.129.130 lsmod | grep batman`  
**Output:**  
```
batman_adv            163840  0 
libcrc32c              16384  1 batman_adv
bridge                126976  1 batman_adv
```  
**Meaning:** The batman_adv kernel module is loaded, along with dependencies (libcrc32c for CRC checks, bridge for bridging). This indicates Batman is active at the kernel level.

### Step 4: Check Active Batman Interfaces
**Command:** `ssh root@10.101.129.130 batctl if`  
**Output:**  
```
eth0: active
```  
**Meaning:** eth0 is an active Batman interface, meaning it's added to the mesh and participating in Batman protocol.

### Step 5: View Mesh Neighbors
**Command:** `ssh root@10.101.129.130 batctl n`  
**Output:**  
```
[B.A.T.M.A.N. adv 2020.4, MainIF/MAC: eth0/ea:03:15:fb:fd:cf (bat0/4a:7d:cb:c5:36:f4 BATMAN_IV)]
IF             Neighbor              last-seen
         eth0	  16:83:90:32:4c:6d    0.550s
```  
**Meaning:** Shows one neighbor in the mesh: MAC 16:83:90:32:4c:6d, last seen 0.550 seconds ago via eth0. The mesh uses BATMAN_IV algorithm, with bat0 as the virtual interface.

### Step 6: Examine Origins Table
**Command:** `ssh root@10.101.129.130 batctl o`  
**Output:**  
```
[B.A.T.M.A.N. adv 2020.4, MainIF/MAC: eth0/ea:03:15:fb:fd:cf (bat0/4a:7d:cb:c5:36:f4 BATMAN_IV)]
   Originator        last-seen (#/255) Nexthop           [outgoingIF]
 * 16:83:90:32:4c:6d    0.020s   (255) 16:83:90:32:4c:6d [      eth0]
```  
**Meaning:** One originator (node) in the mesh with perfect TQ (255), directly reachable via eth0. The asterisk (*) indicates it's selected as best path.

### Step 7: Check Gateways Table
**Command:** `ssh root@10.101.129.130 batctl meshif bat0 gwl`  
**Output:**  
```
[B.A.T.M.A.N. adv 2020.4, MainIF/MAC: eth0/ea:03:15:fb:fd:cf (bat0/4a:7d:cb:c5:36:f4 BATMAN_IV)]
  Router            ( TQ) Next Hop          [outgoingIf]  Bandwidth
```  
**Meaning:** No gateways detected. The table is empty, meaning no nodes are configured as internet gateways.

### Step 8: Review Translation Table
**Command:** `ssh root@10.101.129.130 batctl meshif bat0 tl`  
**Output:**  
```
[B.A.T.M.A.N. adv 2020.4, MainIF/MAC: eth0/ea:03:15:fb:fd:cf (bat0/4a:7d:cb:c5:36:f4 BATMAN_IV), TTVN: 1]
Client             VID Flags    Last seen (CRC       )
33:33:ff:c5:36:f4   -1 [.P....]   0.000   (0xd7053672)
4a:7d:cb:c5:36:f4   -1 [.P....]   0.000   (0xd7053672)
4a:7d:cb:c5:36:f4    0 [.P....]   0.000   (0xaac68459)
01:00:5e:00:00:01   -1 [.P....]   0.000   (0xd7053672)
33:33:ff:f4:27:e6   -1 [.P....]   0.000   (0xd7053672)
33:33:00:00:00:01   -1 [.P....]   0.000   (0xd7053672)
```  
**Meaning:** Translation table shows MAC address mappings for clients. Most entries are multicast addresses (starting with 33:33 or 01:00:5e). Flags [.P....] indicate permanent entries.

### Step 9: Check Backbone Table
**Command:** `ssh root@10.101.129.130 batctl meshif bat0 bbt`  
**Output:**  
```
[B.A.T.M.A.N. adv 2020.4, MainIF/MAC: eth0/ea:03:15:fb:fd:cf (bat0/4a:7d:cb:c5:36:f4 BATMAN_IV), group id: 0xf327]
Originator           VID   last seen (CRC   )
```  
**Meaning:** Backbone table is empty, indicating no backbone nodes (used in bridged setups like B.A.T.M.A.N. V with VLANs).

## Recommendations
- The mesh network is operational but limited to local connectivity.
- If internet access is needed, consider configuring a gateway node.
- Monitor neighbor stability for potential connectivity issues.
- Consider expanding the mesh with additional nodes for redundancy.

## Conclusion
Batman Advanced is successfully deployed and functioning as a basic mesh network with one neighbor. The setup is suitable for local area networking but lacks advanced features like internet routing.
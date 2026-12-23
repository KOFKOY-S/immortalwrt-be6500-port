m = Map("ecm")
m.title = translate("NSS ECM Acceleration Engine")
m.description = translate("Setting NSS ECM Acceleration Engine")

s = m:section(TypedSection, "ecm", translate("Global Settings"))
s.addremove = false
s.anonymous = true

acc_nat = s:option(ListValue, "acceleration_engine", translate("Acceleration Engine"))
acc_nat.default = "auto"
acc_nat:value("disabled", translate("Disabled"))
acc_nat:value("auto", translate("Auto"))
acc_nat:value("sfe", translate("SFE Mode"))
acc_nat:value("ppe", translate("PPE Mode"))
acc_nat:value("ppe-sfe", translate("PPE+SFE Hybrid Mode"))
acc_nat.description = translate("Select the acceleration engine. Disabled turns off ECM acceleration.") .. "（ImmortalWrt 当前 ECM 内核不包含 NSS 前端，因此只提供 SFE / PPE / PPE+SFE）"

e = s:option(Value, "accel_delay_pkts", translate("Acceleration Delay Packets (pkt)"))
e.datatype = "and(uinteger,range(0,128))"
e.default = "0"
e.rmempty = false
e.description = translate("Range: 0-128. Default: 0 (no additional delay). 1 waits for traffic in both directions; 2-128 sets the slow-path packet threshold before acceleration.")

max_con = s:option(Value, "max_con", translate("Max TCP Connection"))
max_con.datatype = "range(1,655350)"
max_con.rmempty = false
max_con.description = translate("This parameter limits the maximum number of connections that TCP can have open at the same time")
max_con.placeholder = 65535
max_con.default = 65535

bridge_acc = s:option(Flag, "bridge_acc", translate("UDP Bridge Hardware Redirect Offload"))
bridge_acc.default = "1"
bridge_acc.description = translate("Afford NATloopback/UDP Relay/Docker Network etc.") .. "（当前 ImmortalWrt 内核未启用 CONFIG_BRIDGE_NETFILTER，此项仅保存到配置，不会改变内核开关）"
bridge_acc.rmempty = false

return m
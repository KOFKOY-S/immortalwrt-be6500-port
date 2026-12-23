module("luci.controller.ecm", package.seeall)

function index()
	if not nixio.fs.access("/etc/config/ecm") then
		return
	end

	local e
	e = entry({"admin", "network", "ecm"}, cbi("ecm"), _("ECM ACC Settings"), 100)
	e.dependent = true
	e.acl_depends = {"luci-app-ecm"}
end
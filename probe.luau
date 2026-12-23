-- PROBE: one-shot transport tests (no loops). Paste into a NEW empty Xeno tab and Execute.
-- Expected output lines start with "PROBE". Press F9 in Roblox (or Xeno Output) to read them.
print("PROBE start")

local okHealth, healthText = pcall(function()
	return game:HttpGet("http://127.0.0.1:8393/health")
end)
print("PROBE HttpGet /health ok=", okHealth, "result=", okHealth and string.sub(tostring(healthText), 1, 120) or tostring(healthText))

local okBridge, bridgeText = pcall(function()
	return game:HttpGet("http://127.0.0.1:8393/bridge.luau")
end)
if okBridge and type(bridgeText) == "string" then
	print("PROBE HttpGet /bridge.luau ok=true bytes=", #bridgeText, "head=", string.sub(bridgeText, 1, 60))
else
	print("PROBE HttpGet /bridge.luau ok=false result=", tostring(bridgeText))
end

local reqFn = request or http_request
print("PROBE request function type=", type(reqFn))
if type(reqFn) == "function" then
	local okReq, res = pcall(reqFn, { Url = "http://127.0.0.1:8393/health", Method = "GET" })
	local statusCode = nil
	local body = nil
	if okReq and type(res) == "table" then
		statusCode = res.StatusCode or res.Status or res.statusCode
		body = res.Body or res.body
	end
	print("PROBE request /health ok=", okReq, "status=", tostring(statusCode), "body=", body and string.sub(tostring(body), 1, 120) or tostring(res))
end

print("PROBE done - if you see this line, transport is fine and the full bridge can be started")

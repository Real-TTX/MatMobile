// MatgateScreen – a session on Matgate (/app/api/screen/{id}); see Package.swift and docs/MATGATE.md section 5. A port of ThixGate's
// ThixGate.Core/Business/MatgateScreen.cs, the native client of Matgate's app screen socket (Matgate Web/EndpointMapping.AppScreen.cs,
// Display/ScreenSession.cs):
//   ScreenJSON            the JSON of the headers (whole numbers stay Int64, flags read as Matgate's ScreenJson.Flag)
//   ScreenWire            [UInt32 BE header length][UTF-8 JSON {"kind":"evt","op","data"}][payload]
//   WebSocketChannel      NWConnection + NWProtocolWebSocket (Bearer header, 64 MiB), the status of a refused upgrade by a probe
//   TileDecoder           "screen.tiles": bgrx-zlib (RFC 1950) into the Framebuffer, sized from screenWidth/screenHeight
//   MatgateScreenBackend  the ScreenBackend: acks every tile, answers screen.auth through the host, screen.input/config/key/sas/clip.set

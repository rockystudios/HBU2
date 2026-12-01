import http from "node:http";
import { fileURLToPath } from "node:url";
import express from "express";
import { bootstrap } from "@mercuryworkshop/proxy-bootstrap";

const port = Number(process.env.PORT || 3030);
if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error("PORT must be between 1 and 65535.");
const publicOrigin = new URL(process.env.PROXY_ORIGIN || `http://localhost:${port}`);
if (!["http:", "https:"].includes(publicOrigin.protocol) || publicOrigin.origin === "null" ||
    publicOrigin.username || publicOrigin.password || publicOrigin.pathname !== "/" || publicOrigin.search || publicOrigin.hash) {
  throw new Error("PROXY_ORIGIN must be an HTTP(S) origin without a path, credentials, query, or fragment.");
}
const { routeRequest, routeUpgrade } = await bootstrap();
const app = express();
app.disable("x-powered-by");
app.use((req, res, next) => {
  if (routeRequest(req, res)) return;
  next();
});
app.use(express.static(fileURLToPath(new URL("./public", import.meta.url))));
const server = http.createServer(app);
server.on("upgrade", (req, socket, head) => {
  if (req.headers.origin !== publicOrigin.origin) {
    socket.end("HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n");
    return;
  }
  routeUpgrade(req, socket, head);
});
server.listen(port, "127.0.0.1", () => console.log(`HBU proxy listening on 127.0.0.1:${port}`));

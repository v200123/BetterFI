// 用法见 MacOS/README.md。仅使用随机回环端口、虚构凭据和单像素测试图片。
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { once } from "node:events";
import { createServer } from "node:http";
import { createServer as createSmtp } from "node:net";
import { createInterface } from "node:readline";

const executable = process.argv[2];
assert.ok(executable);
const secret = "example-only-not-a-real-key";
const jpeg = "/9j/4AAQSkZJRgABAQAASABIAAD/4QBARXhpZgAATU0AKgAAAAgAAYdpAAQAAAABAAAAGgAAAAAAAqACAAQAAAABAAAAAaADAAQAAAABAAAAAQAAAAD/wAARCAABAAEDASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9sAQwACAgICAgIDAgIDBQMDAwUGBQUFBQYIBgYGBgYICggICAgICAoKCgoKCgoKDAwMDAwMDg4ODg4PDw8PDw8PDw8P/9sAQwECAgIEBAQHBAQHEAsJCxAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQ/90ABAAB/9oADAMBAAIRAxEAPwD+f+iiigD/2Q==";
const received = [];
const server = createServer(async (req, res) => {
    const chunks = [];
    for await (const chunk of req) chunks.push(chunk);
    received.push({ url: req.url, headers: req.headers, body: Buffer.concat(chunks) });
    res.writeHead(req.url.startsWith("/reject") ? 403 : 200, { "Content-Type": "application/json" });
    res.end(JSON.stringify({ code: req.url === "/" + secret ? 200 : 0, ok: true, status: "ok", errcode: req.url.startsWith("/deny") ? 40013 : 0, retcode: 0, message: secret }));
});

// 解码单条客户端文本帧，不建立外部 WebSocket 连接。
let socketMessage;
server.on("upgrade", (req, socket) => {
    const accept = createHash("sha1").update(req.headers["sec-websocket-key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest("base64");
    socket.write("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + accept + "\r\n\r\n");
    let pending = Buffer.alloc(0);
    socket.on("data", bytes => {
        pending = Buffer.concat([pending, bytes]);
        if (pending.length < 8 || socketMessage) return;
        const extended = (pending[1] & 127) === 126;
        const length = extended ? pending.readUInt16BE(2) : pending[1] & 127;
        const start = extended ? 8 : 6;
        if (pending.length < start + length) return;
        const body = pending.subarray(start, start + length);
        for (let i = 0; i < length; i++) body[i] ^= pending[start - 4 + (i % 4)];
        socketMessage = JSON.parse(body.toString());
    });
    socket.on("end", () => socket.end());
});

async function send(channel, values, image, success = true) {
    const worker = spawn(executable, ["--notify"], { stdio: "pipe", timeout: 10000 });
    let out = "", err = "";
    worker.stdout.on("data", data => out += data);
    worker.stderr.on("data", data => err += data);
    worker.stdin.write(JSON.stringify({ action: "send", event: "tcg.end", message: "本机模拟推送", timestamp: 1700000000,
        success: false, channel, values, screenshot: image }) + "\n");
    const [code] = await once(worker, "close");
    assert.ok(!out.includes(secret) && !err.includes(secret), "不可回显密钥或接收方响应");
    assert.equal(code, success ? 0 : 1, channel + " " + out);
    assert.equal(JSON.parse(out).success, success);
}

// 无认证的本机 SMTP 存根，只在内存中检查附件，不转发邮件。
const email = [];
const smtp = createSmtp(connection => {
    let data = false;
    connection.write("220 test ESMTP ready\r\n");
    const lines = createInterface({ input: connection });
    lines.on("line", line => {
        if (data && line !== ".") { email.push(line); return; }
        if (line === "QUIT") { connection.end("221 bye\r\n"); return; }
        data = line === "DATA";
        connection.write(data ? "354 continue\r\n" : "250 OK\r\n");
    });
});
smtp.listen(0, "127.0.0.1");
await once(smtp, "listening");
server.listen(0, "127.0.0.1");
await once(server, "listening");
const base = "http://127.0.0.1:" + server.address().port;
const last = () => received.at(-1);
const json = () => JSON.parse(last().body.toString());
try {
    await send("Webhook", { WebhookEndpoint: base + "/push", WebhookSendTo: "sample" });
    assert.deepEqual([json().event, json().message, json().result, json().send_to, json().screenshot], ["tcg.end", "本机模拟推送", 1, "sample", null]);
    await send("Webhook", { WebhookEndpoint: base + "/push" }, jpeg);
    assert.equal(Buffer.from(json().screenshot, "base64").readUInt16BE(), 0xffd8);
    await send("Webhook", { WebhookEndpoint: base + "/reject?token=" + secret }, undefined, false);
    const before = received.length;
    await send("Webhook", { WebhookEndpoint: base + "/push" }, "aW52YWxpZA==", false);
    await send("Invalid", {}, undefined, false);
    assert.equal(received.length, before);
    await send("WebSocket", { WebSocketEndpoint: base.replace("http:", "ws:") }, jpeg);
    assert.equal(socketMessage.event, "tcg.end");
    assert.equal(socketMessage.screenshot, jpeg);
    assert.equal(socketMessage.result, "Fail");
    await send("Email", { SmtpServer: "127.0.0.1", SmtpPort: String(smtp.address().port),
        FromEmail: "test@example.invalid", FromName: "test", ToEmail: "test@example.invalid" }, jpeg);
    assert.ok(email.some(line => line.includes("screenshot.jpg")));
    await send("Telegram", { TelegramApiBaseUrl: base, TelegramChatId: "123", TelegramBotToken: secret,
        TelegramProxyEnabled: "false" });
    assert.equal(last().url, "/bot" + secret + "/sendMessage");
    assert.equal(json().chat_id, "123");
    await send("Feishu", { FeishuWebhookUrl: base + "/feishu" });
    assert.equal(json().msg_type, "interactive");
    await send("Gotify", { GotifyUrl: base, GotifyNotifyLevel: "6", GotifyAppToken: secret });
    assert.equal(last().headers["x-gotify-key"], secret);
    assert.equal(json().priority, 6);
    await send("Bark", { BarkApiEndpoint: base, BarkDeviceKeys: secret, BarkLevel: "passive", BarkIsArchive: "0" });
    assert.equal(last().url, "/" + secret);
    assert.equal(json().level, "passive");
    assert.equal(json().isArchive, "0");
    await send("OneBot", { OneBotEndpoint: base, OneBotUserId: "42", OneBotToken: secret }, jpeg);
    assert.equal(last().url, "/send_msg");
    assert.match(last().body.toString(), /iVBOR/);
    await send("Discord", { DiscordNotificationMode: "Webhook", DiscordWebhookUrl: base + "/discord", DiscordWebhookImageEncoder: "WebP" }, jpeg);
    assert.ok(last().body.includes("WEBP"));
    await send("DingDing", { DingdingWebhookUrl: base + "/ding?access_token=demo", DingDingSecret: secret });
    assert.ok(last().url.includes("sign="));
    await send("DingDing", { DingdingWebhookUrl: base + "/deny?access_token=demo", DingDingSecret: secret }, undefined, false);
    await send("Workweixin", { WorkweixinWebhookUrl: base + "/work" }, jpeg);
    assert.equal(JSON.parse(received.at(-2).body.toString()).msgtype, "image");
    assert.equal(json().msgtype, "text");
    if (process.argv[3]) {
        const start = received.length;
        const swift = spawn(process.argv[3], [base], { stdio: "inherit", timeout: 30000 });
        const [code] = await once(swift, "close");
        assert.equal(code, 0);
        const messages = received.slice(start);
        assert.equal(messages[0].url, "/test");
        assert.ok(messages.slice(1).every(item => item.url === "/saved?test=private"));
        assert.deepEqual(messages.map(item => JSON.parse(item.body.toString()).event),
            ["notify.test", "tcg.end", "group.end", "js.error", "js.custom", "js.custom", "js.custom", "js.custom"]);
    }
    console.log("本机通知发送、图片格式、错误反馈和凭据保护检查通过");
} finally {
    smtp.close();
    server.close();
    server.closeAllConnections();
}

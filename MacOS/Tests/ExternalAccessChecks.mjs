// 用法：node MacOS/Tests/ExternalAccessChecks.mjs <BetterFI.Mac.ExternalAccess 路径>
// 只启动外部访问子进程，用标准输入输出模拟 Swift 端，不连接游戏或读写用户配置。
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { randomBytes, randomUUID } from "node:crypto";
import { once, on } from "node:events";
import { get } from "node:http";
import { createServer } from "node:net";
import { createInterface } from "node:readline";

const executable = process.argv[2];
assert.ok(executable, "请传入 BetterFI.Mac.ExternalAccess 路径");
const methods = { status: "get_bgi_runtime_status", tcg: "get_bgi_tcg_status",
    triggers: "get_bgi_trigger_status", map: "get_bgi_map_summary", stop: "stop_bgi_task" };
const controls = { stop: methods.stop, start: "start_bgi_task", setTrigger: "set_bgi_trigger" };
const recovery = { tcgRecovery: "wait_bgi_tcg_recovery", resolveTcgRecovery: "resolve_bgi_tcg_recovery" };
const moves = { tcgBoard: "get_bgi_tcg_board", tcgStep: "step_bgi_tcg" };
const actions = ["hand", "skills", "left", "right", "up", "down", "cursorLeft", "cursorRight",
    "cursorUp", "cursorDown", "select", "inspect", "cancel", "confirm", "endRound"];
const controlCases = [["start", { task: "enterGame" }], ["start", { task: "tcg" }], ["start", { task: "realtime" }],
    ["setTrigger", { trigger: "autoPick", enabled: false }]];
// 一像素 PNG，仅供验证图片内容与 MIME 类型，不读取屏幕或磁盘图片。
const screenshot = { mimeType: "image/png",
    data: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" };
const protocolVersion = "2025-11-25";

// 避免占用用户实际设置的访问端口。
async function freePort() {
    const socket = createServer().listen(0, "127.0.0.1");
    await once(socket, "listening");
    const { port } = socket.address();
    socket.close();
    await once(socket, "close");
    return port;
}

// 每种开关组合独立启动。端口冲突时只允许返回错误，其余场景要求 stdin 关闭后正常退出。
async function check(options, run, handleTcg) {
    const config = { port: options.port ?? await freePort(), httpEnabled: true, webSocketEnabled: true,
        mcpEnabled: true, allowControl: false, allowScreenshot: false, token: randomBytes(32).toString("base64url"),
        processId: process.pid, startedAtUtc: new Date().toISOString(), version: "0.1.0", ...options };
    const child = spawn(executable, [], { stdio: ["pipe", "pipe", "inherit"] });
    const closed = once(child, "close");
    const lines = createInterface({ input: child.stdout });
    const send = value => child.stdin.write(JSON.stringify(value) + "\n");
    const base = "http://127.0.0.1:" + config.port;
    const auth = { Authorization: "Bearer " + config.token };
    const calls = [];
    let sequence = 0;
    try {
        const first = once(lines, "line", { signal: AbortSignal.timeout(15000) });
        send(config);
        const [line] = await Promise.race([first, closed.then(() => [])]);
        assert.ok(line, "子进程未报告启动结果");
        const startup = JSON.parse(line);
        if (!run) return assert.ok(startup.error, "端口冲突时必须报告启动失败");
        assert.equal(startup.ready, true, startup.error);
        lines.on("line", data => {
            const { id, method, arguments: args } = JSON.parse(data);
            const isTcg = Object.hasOwn(recovery, method) || Object.hasOwn(moves, method);
            assert.ok(Number.isInteger(id) && (Object.hasOwn(methods, method) ||
                Object.hasOwn(controls, method) || method === "screenshot" || isTcg), "未知的 Swift 请求");
            calls.push({ method, args });
            const result = isTcg ? handleTcg(method, args) : method === "screenshot" ? screenshot : { probe: method };
            send({ id, result });
        });
        await run({ config, base, auth, send, calls, request, rpc, tool });
    } finally {
        child.stdin.end();
        const timeout = setTimeout(() => child.kill("SIGKILL"), 8000);
        const [code, signal] = await closed;
        clearTimeout(timeout);
        assert.equal(signal, null, "关闭 stdin 后子进程未自行退出");
        if (run) assert.equal(code, 0, "外部访问子进程异常退出");
    }

    // 传入 headers 时完整替换默认鉴权，避免无令牌测试误带凭据。
    async function request(path, expected = 200, init = {}) {
        const response = await fetch(base + path, { headers: auth, signal: AbortSignal.timeout(8000), ...init });
        assert.equal(response.status, expected, path + " 响应状态不符，实际为 " + response.status);
        return response;
    }

    // SDK 可返回单个 JSON 或事件流。按请求编号取对应结果，跳过流开头的空事件。
    async function rpc(method, params = {}, denied = false, signal = AbortSignal.timeout(8000)) {
        const id = method.startsWith("notifications/") ? undefined : ++sequence;
        const response = await request("/mcp", id ? 200 : 202, {
            method: "POST", signal, headers: { ...auth, Accept: "application/json, text/event-stream",
                "Content-Type": "application/json", "MCP-Protocol-Version": protocolVersion },
            body: JSON.stringify({ jsonrpc: "2.0", id, method, params })
        });
        if (!id) return;
        const body = await response.text();
        const reply = response.headers.get("content-type")?.includes("text/event-stream")
            ? body.split(/\r?\n/).filter(s => /^data:\s*\{/.test(s)).map(s => JSON.parse(s.slice(5))).find(r => r.id === id)
            : JSON.parse(body);
        assert.equal(reply?.id, id, method);
        if (denied) return assert.ok(reply.error || reply.result?.isError, params.name + " 不应允许调用");
        assert.equal(reply.error, undefined, JSON.stringify(reply.error));
        return reply.result;
    }

    // 工具必须返回可供客户端直接读取的结构化数据。
    async function tool(name, args = {}) {
        const result = await rpc("tools/call", { name, arguments: args });
        assert.ok(!result.isError && result.structuredContent, name);
        return result.structuredContent;
    }
}

// fetch 会重写 Host，直接用本机 HTTP 请求验证非法主机名是否被拒绝。
function checkHost(base, auth) {
    return new Promise((resolve, reject) => {
        get(base + "/api/v1/health", { headers: { ...auth, Host: "untrusted.invalid" },
            signal: AbortSignal.timeout(5000) }, response => {
            response.resume();
            resolve(response.statusCode);
        }).on("error", reject);
    });
}

// 历史两条应按顺序回放。收到回放后再写入第三条，确认同一连接也能收到实时消息。
async function checkSocket({ base, auth, send }) {
    const socket = new WebSocket(base.replace("http:", "ws:") + "/ws/v1/logs", { headers: auth });
    const messages = [];
    try {
        for await (const [event] of on(socket, "message", { signal: AbortSignal.timeout(6000) })) {
            const log = JSON.parse(event.data);
            if (log.source !== "BetterFI") continue;
            messages.push(log.message);
            if (messages.length === 2) send({ log: "实时", source: "BetterFI" });
            if (messages.length === 3) break;
        }
        assert.deepEqual(messages, ["历史", "测试", "实时"]);
    } finally {
        socket.close();
    }
}

// MCP 控制和截图权限彼此独立，关闭时不能靠直接调用工具名称绕过限制。
async function checkTools({ rpc, config, calls }) {
    const hello = await rpc("initialize", { protocolVersion, capabilities: {}, clientInfo: { name: "test", version: "1" } });
    assert.equal(hello.protocolVersion, protocolVersion);
    await rpc("notifications/initialized");
    const tools = (await rpc("tools/list")).tools;
    const names = tools.map(t => t.name);
    for (const name of ["get_bgi_health", "get_bgi_version", "get_bgi_logs", ...Object.values(methods).filter(n => n !== methods.stop)])
        assert.ok(names.includes(name), name);
    for (const name of Object.values(controls)) assert.equal(names.includes(name), config.allowControl, name);
    const runtimeDescription = tools.find(t => t.name === methods.status).description;
    assert.match(runtimeDescription, /gameEntryState/);
    assert.match(runtimeDescription, /controllerMode.*BetterFI.*手柄偏好/);
    assert.equal(names.includes("get_bgi_screenshot"), config.allowScreenshot);
    const canPlay = config.allowScreenshot && config.allowControl;
    for (const name of Object.values({ ...recovery, ...moves })) assert.equal(names.includes(name), canPlay, name);
    const before = calls.length;
    if (!canPlay) {
        await rpc("tools/call", { name: recovery.tcgRecovery, arguments: { timeoutSeconds: 0 } }, true);
        await rpc("tools/call", { name: recovery.resolveTcgRecovery, arguments: { requestId: "test", action: "wait" } }, true);
        await rpc("tools/call", { name: moves.tcgBoard, arguments: {} }, true);
        await rpc("tools/call", { name: moves.tcgStep, arguments: { frameId: randomUUID(), action: "hand" } }, true);
    } else {
        const board = tools.find(t => t.name === moves.tcgBoard).inputSchema;
        const step = tools.find(t => t.name === moves.tcgStep).inputSchema;
        assert.deepEqual(Object.keys(board.properties), ["waitMilliseconds"]);
        assert.deepEqual(board.required ?? [], []);
        assert.deepEqual(Object.keys(step.properties).sort(), ["action", "frameId"]);
        assert.deepEqual(step.required.toSorted(), ["action", "frameId"]);
    }
    if (!config.allowControl) {
        for (const [method, args] of [["stop", {}], ...controlCases])
            await rpc("tools/call", { name: controls[method], arguments: args }, true);
    } else {
        // 仅允许传入明确的任务标识，不能借启动入口指定游戏路径、账号或额外命令。
        const start = tools.find(t => t.name === controls.start);
        assert.deepEqual(Object.keys(start.inputSchema.properties), ["task"]);
        assert.deepEqual(start.inputSchema.required, ["task"]);
        assert.match(start.inputSchema.properties.task.description, /enterGame/);
        assert.match(start.description, /enterGame.*触屏/);
        for (const args of [{}, { task: "launch" }, { task: "enterGame", path: "/tmp/game" },
            { task: "enterGame", account: "test" }, { task: "enterGame", command: "other" }])
            await rpc("tools/call", { name: controls.start, arguments: args }, true);
    }
    if (!config.allowScreenshot) await rpc("tools/call", { name: "get_bgi_screenshot", arguments: {} }, true);
    assert.equal(calls.length, before, "禁止的操作被转发到 Swift");
}

// 三协议共用端口，验证鉴权、调用路由以及进程冲突隔离。
await check({ allowControl: true }, async service => {
    const { base, config, auth, send, request, tool, calls } = service;
    await check({ port: config.port });
    for (const [path, method] of [["/api/v1/health", "GET"], ["/mcp", "POST"],
        ["/api/v1/tasks/stop", "POST"], ["/ws/v1/logs", "GET"]]) {
        await request(path, 401, { method, headers: {} });
        await request(path, 401, { method, headers: { Authorization: "Bearer wrong" } });
    }
    assert.ok([400, 403].includes(await checkHost(base, auth)), "非法 Host 未被拒绝");
    const origin = await fetch(base + "/api/v1/tasks/stop", { method: "POST", headers: { ...auth, Origin: "https://untrusted.invalid" },
        signal: AbortSignal.timeout(5000) });
    assert.ok([400, 403].includes(origin.status), "非法 Origin 未被拒绝");
    assert.deepEqual(calls, []);
    await checkTools(service);
    for (const health of [await (await request("/api/v1/health")).json(), await tool("get_bgi_health")]) {
        assert.equal(health.status, "healthy");
        assert.equal(health.instanceRole, "Primary");
        assert.equal(health.processId, process.pid);
        assert.equal(Date.parse(health.startedAtUtc), Date.parse(config.startedAtUtc));
        assert.ok(health.uptimeSeconds >= 0);
    }
    const version = await (await request("/api/v1/version")).json();
    assert.equal(version.product, "BetterFI");
    assert.equal(version.version, config.version);
    assert.equal(version.apiVersion, "v1");
    assert.deepEqual(await tool("get_bgi_version"), version);
    for (const log of ["历史", "测试"]) send({ log, source: "BetterFI" });
    for (const [method, name] of Object.entries(methods)) {
        const result = method === "stop" ? await request("/api/v1/tasks/stop", 200, { method: "POST" })
            : await request("/api/v1/" + method);
        assert.deepEqual(await result.json(), { probe: method });
        assert.deepEqual(await tool(name), { probe: method });
    }
    assert.equal(calls.filter(c => c.method === "stop").length, 2);
    // 仅 MCP 支持的控制操作必须把目标和布尔值原样传给 Swift。
    for (const [method, args] of controlCases) {
        assert.deepEqual(await tool(controls[method], args), { probe: method });
        assert.deepEqual(calls.at(-1), { method, args });
    }
    await request("/api/v1/tasks/start", 404, { method: "POST" });
    await request("/api/v1/screenshot", 404);
    for (const data of [await (await request("/api/v1/logs?limit=1")).json(), await tool("get_bgi_logs", { limit: 1 })]) {
        const logs = data.logs ?? data.items ?? data;
        assert.deepEqual(logs.map(log => log.message), ["测试"]);
    }
    await checkSocket(service);
});

// 仅开启一个协议时，其他入口不可达。未授权停止时不能下发任何停止请求。
await check({ httpEnabled: false, webSocketEnabled: false }, checkTools);
await check({ httpEnabled: false, webSocketEnabled: false, allowScreenshot: true }, async service => {
    await service.request("/api/v1/health", 404);
    await service.request("/ws/v1/logs", 404);
    await checkTools(service);
    assert.deepEqual(await service.tool(methods.tcg), { probe: "tcg" });
    const shot = await service.rpc("tools/call", { name: "get_bgi_screenshot", arguments: {} });
    const image = shot.content.find(item => item.type === "image");
    assert.equal(image?.mimeType, screenshot.mimeType);
    assert.equal(image.data, screenshot.data);
});
await check({ mcpEnabled: false, webSocketEnabled: false, allowScreenshot: true }, async ({ request, calls }) => {
    await request("/mcp", 404, { method: "POST" });
    await request("/ws/v1/logs", 404);
    await request("/api/v1/tasks/stop", 404, { method: "POST" });
    await request("/api/v1/screenshot", 404);
    await request("/api/v1/version");
    assert.deepEqual(calls, []);
});

// 七圣长轮询只在用户同时授权控制和截图后生效。使用模拟画面检查图片与结构化数据分离。
const { tcgRecovery: wait, resolveTcgRecovery: resolve } = recovery;
const situation = { pending: true, running: true, requestId: "duel-1", kind: "replacement",
    reason: "等待出战角色选择", phase: "characterTakenOut", evidence: "pick:1:2",
    actions: ["pick2", "pick3", "wait", "stop"], focus: 2, defeated: [1], mimeType: "image/jpeg" };
const gameImage = Buffer.from("模拟单帧画面").toString("base64");
let running = true;
let pollsBeforePending = Infinity;
let answered = false;
let disconnect;
await check({ allowControl: true, allowScreenshot: true }, async service => {
    const { request, tool, rpc, calls } = service;
    await checkTools(service);
    await request("/api/v1/tcg/recovery", 404);
    await request("/api/v1/tcg/recovery/resolve", 404, { method: "POST" });
    // 非法参数不应进入 Swift 命令通道。
    const decision = { requestId: situation.requestId, action: "pick3", focus: 2 };
    for (const seconds of [-1, 26])
        await rpc("tools/call", { name: wait, arguments: { timeoutSeconds: seconds } }, true);
    for (const args of [{ requestId: "" }, { action: "Y" }, { action: "pay" }, { focus: undefined }, { focus: 0 }, { focus: 4 }])
        await rpc("tools/call", { name: resolve, arguments: { ...decision, ...args } }, true);
    assert.equal(calls.length, 0, "非法恢复指令已到达 Swift");

    // 零秒只查一次。到期不终止对局，也不调用常规截图接口。
    const sample = await tool(wait, { timeoutSeconds: 0 });
    assert.equal(sample.pending, false);
    assert.equal(sample.running, true);
    assert.equal(calls.length, 1);
    const start = Date.now();
    const timeout = await rpc("tools/call", { name: wait, arguments: { timeoutSeconds: 1 } });
    assert.ok(!timeout.isError && !timeout.structuredContent.pending && timeout.structuredContent.running);
    assert.ok(Date.now() - start >= 900 && calls.length >= 3, "等待过程没有轮询");
    assert.ok(calls.every(c => c.method === "tcgRecovery") && timeout.content.every(c => c.type !== "image"));

    // 收到首次查询时模拟客户端断开，取消后不得在后台继续向 Swift 轮询。
    const interrupted = calls.length;
    const client = new AbortController();
    disconnect = () => client.abort();
    await assert.rejects(rpc("tools/call", { name: wait, arguments: { timeoutSeconds: 3 } }, false, client.signal),
        { name: "AbortError" });
    disconnect = undefined;
    await new Promise(done => setTimeout(done, 850));
    assert.equal(calls.length, interrupted + 1, "客户端断开后仍在轮询");

    // 第二次查询才有求助，图片只出现一次，正文与结构化信息保持一致。
    pollsBeforePending = 1;
    const before = calls.length;
    const event = await rpc("tools/call", { name: wait, arguments: {} });
    assert.equal(calls.length, before + 2);
    const { instruction, ...info } = event.structuredContent;
    assert.ok(instruction);
    assert.deepEqual(info, situation);
    assert.deepEqual(JSON.parse(event.content.find(c => c.type === "text").text), event.structuredContent);
    assert.deepEqual(event.content.filter(c => c.type === "image"), [{ type: "image", mimeType: "image/jpeg", data: gameImage }]);
    assert.deepEqual(await tool(resolve, decision), { accepted: true });
    assert.deepEqual(calls.at(-1), { method: "resolveTcgRecovery", args: decision });
    const stale = await rpc("tools/call", { name: resolve, arguments: decision });
    assert.ok(stale.isError && stale.content[0].text.includes("失效"), "已使用的编号必须被拒绝");

    // 任务结束时立刻停止等待，无焦点的 wait 也必须携带请求编号。
    await rpc("tools/call", { name: resolve, arguments: { requestId: "old", action: "wait" } }, true);
    assert.deepEqual(calls.at(-1).args, { requestId: "old", action: "wait", focus: null });
    running = false;
    const done = calls.length;
    const stopped = await tool(wait, { timeoutSeconds: 25 });
    assert.ok(!stopped.pending && !stopped.running);
    assert.equal(calls.length, done + 1);
}, (method, args) => {
    if (method === "tcgRecovery") {
        disconnect?.();
        if (!running || answered || pollsBeforePending-- > 0) return { pending: false, running };
        return { ...situation, data: gameImage };
    }
    if (answered || args.requestId !== situation.requestId) return { error: "请求已失效" };
    answered = true;
    return { accepted: true };
});

// 独立验证 AI 逐步出牌。模拟 Swift 每次返回新编号，观察和操作都只允许通过 MCP 调用。
let frameId;
let receivedAt;
let boardUnavailable = false;
await check({ allowControl: true, allowScreenshot: true }, async ({ request, rpc, calls }) => {
    const { tcgBoard, tcgStep } = moves;
    await request("/api/v1/tcg/board", 404);
    await request("/api/v1/tcg/step", 404, { method: "POST" });

    // 拒绝不合法的等待、帧编号、动作组合和附加键码，无效请求不能进入 Swift 管道。
    for (const args of [{ waitMilliseconds: -1 }, { waitMilliseconds: 5001 }, { waitMilliseconds: 1.5 }, { waitMilliseconds: "0" },
        { waitMilliseconds: 0, action: "select" }, { path: "/tmp/frame" }])
        await rpc("tools/call", { name: tcgBoard, arguments: args }, true);
    const valid = { frameId: randomUUID(), action: "select" };
    for (const fields of [{ frameId: undefined }, { frameId: "" }, { frameId: "other" }, { frameId: "00000000-0000-0000-0000-000000000000" },
        { frameId: valid.frameId.replaceAll("-", "") }, { action: undefined }, { action: "Y" },
        { action: "select confirm" }, { action: ["select", "confirm"] }, { action: "quit" },
        { keyCode: 49 }, { hold: 1300 }, { waitMilliseconds: 0 }])
        await rpc("tools/call", { name: tcgStep, arguments: { ...valid, ...fields } }, true);
    assert.deepEqual(calls, [], "非法逐步操作已到达 Swift");

    // 等待只发生在协议层，每次请求恰好取一次画面，图像不能重复出现在正文或结构化结果里。
    async function checkFrame(method, args) {
        const before = calls.length;
        const start = performance.now();
        const reply = await rpc("tools/call", { name: moves[method], arguments: args });
        const sent = method === "tcgStep";
        assert.deepEqual(calls.slice(before), [{ method, args: sent ? args : null }]);
        if (args?.waitMilliseconds) assert.ok(receivedAt - start >= args.waitMilliseconds - 50, "未等待就向 Swift 取帧");
        assert.ok(!reply.isError);
        assert.deepEqual(reply.content.map(c => c.type), ["text", "image"]);
        assert.deepEqual(reply.content[1], { type: "image", mimeType: "image/jpeg", data: gameImage });
        const state = reply.structuredContent;
        assert.deepEqual(JSON.parse(reply.content[0].text), state);
        assert.ok(!Object.hasOwn(state, "data") && !reply.content[0].text.includes(gameImage));
        assert.equal(state.phase, "myAction");
        assert.deepEqual(state.actions, actions);
        assert.equal(state.frameId, frameId);
        assert.equal(state.sent, sent);
        return state.frameId;
    }
    await checkFrame("tcgBoard");
    await checkFrame("tcgBoard", { waitMilliseconds: 0 });
    let current = await checkFrame("tcgBoard", { waitMilliseconds: 5000 });
    for (const action of actions) current = await checkFrame("tcgStep", { frameId: current, action });

    // 业务错误只返回文字。不得重试发键、退回普通截图或拿上一次的画面充数。
    boardUnavailable = true;
    const before = calls.length;
    for (const [name, args] of [[tcgStep, valid], [tcgBoard, {}]]) {
        const denied = await rpc("tools/call", { name, arguments: args });
        assert.equal(denied.isError, true);
        assert.deepEqual(denied.content, [{ type: "text", text: "模拟牌局不可用" }]);
    }
    assert.deepEqual(calls.slice(before), [{ method: "tcgStep", args: valid }, { method: "tcgBoard", args: null }]);
}, method => {
    receivedAt = performance.now();
    if (boardUnavailable) return { error: "模拟牌局不可用" };
    frameId = randomUUID();
    return { phase: "myAction", actions, frameId, sent: method === "tcgStep", mimeType: "image/jpeg", data: gameImage };
});
console.log("外部访问服务、自动进入游戏权限、七圣 AI 求助和逐步出牌检查通过");

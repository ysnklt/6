// 创建一个websocket服务器
const WebSocket = require("ws");
const express = require("express");
const path = require("path");
const jwt = require("jsonwebtoken");
const bcrypt = require("bcryptjs");
const fs = require("fs");

const app = express();
const server = require("http").createServer(app);
const wss = new WebSocket.Server({
  server,
  path: "/websocket",
});

// 读取配置文件
const config = JSON.parse(fs.readFileSync(path.join(__dirname, "config.json"), "utf8"));

app.use(express.json());

app.use(express.static(path.join(__dirname, "public")));
// 【新增】：将录音文件夹独立出来，不再受 public 文件夹覆盖的影响
app.use('/records', express.static(path.join(__dirname, "public/records")));

// 存储已失效的token
const invalidTokens = new Set();

// JWT 认证中间件
const authenticateToken = (req, res, next) => {
  const authHeader = req.headers["authorization"];
  const token = authHeader && authHeader.split(" ")[1];

  if (!token) {
    return res.status(401).json({ message: "未提供认证令牌" });
  }

  // 检查token是否已失效
  if (invalidTokens.has(token)) {
    return res.status(403).json({ message: "token已失效" });
  }

  jwt.verify(token, config.jwtSecret, (err, decoded) => {
    if (err) {
      return res.status(403).json({ message: "无效的认证令牌" });
    }
    
    // 检查token版本是否匹配
    if (decoded.version !== config.tokenVersion) {
      return res.status(403).json({ message: "token已过期，请重新登录" });
    }
    
    req.user = decoded;
    next();
  });
};

// 登录接口
app.post("/login", async (req, res) => {
  const { username, password } = req.body;

  if (username !== config.user.username) {
    return res.status(401).json({ message: "用户名或密码错误" });
  }

  const validPassword = await bcrypt.compare(password, config.user.password);
  if (!validPassword) {
    return res.status(401).json({ message: "用户名或密码错误" });
  }

  const token = jwt.sign(
    { 
      username,
      version: config.tokenVersion 
    }, 
    config.jwtSecret, 
    { expiresIn: "24h" }
  );
  res.json({ token });
});

// 修改用户信息接口
app.post("/change-user-info", authenticateToken, async (req, res) => {
  const { oldPassword, newUsername, newPassword } = req.body;

  // 验证旧密码
  const validPassword = await bcrypt.compare(oldPassword, config.user.password);
  if (!validPassword) {
    return res.json({ message: "原密码错误" });
  }

  let hasChanges = false;

  // 更新用户名（如果提供）
  if (newUsername && newUsername !== config.user.username) {
    config.user.username = newUsername;
    hasChanges = true;
  }

  // 更新密码（如果提供）
  if (newPassword) {
    const hashedPassword = await bcrypt.hash(newPassword, 10);
    config.user.password = hashedPassword;
    hasChanges = true;
  }

  // 如果有任何更改，增加token版本号
  if (hasChanges) {
    config.tokenVersion += 1;
  }

  // 保存更新后的配置
  fs.writeFileSync(
    path.join(__dirname, "config.json"),
    JSON.stringify(config, null, 2)
  );

  res.json({
    message: "用户信息修改成功",
    username: config.user.username,
    needRelogin: hasChanges // 告诉前端是否需要重新登录
  });
});

// 退出登录接口
app.post("/logout", authenticateToken, (req, res) => {
  const authHeader = req.headers["authorization"];
  const token = authHeader && authHeader.split(" ")[1];
  
  // 将当前token加入黑名单
  invalidTokens.add(token);
  
  // 设置一个定时器，24小时后从黑名单中移除（与token过期时间一致）
  setTimeout(() => {
    invalidTokens.delete(token);
  }, 24 * 60 * 60 * 1000);

  res.json({ message: "退出登录成功" });
});

// 自定义前端路由处理中间件
app.use((req, res, next) => {
  if (
    req.path.startsWith("/userPool") ||
    req.path.startsWith("/executeTask") ||
    req.path.startsWith("/websocket") ||
    req.path.startsWith("/api") || // ==== 此处已放行 api ====
    req.path.startsWith("/record")   // ✅ 关键修复：放行录音直传接口，防止被当成网页拦截
  ) {
    return next();
  }

  res.sendFile(path.join(__dirname, "public", "index.html"));
});

// ================= 数据持久化逻辑 (代替原来的内存池) =================

// 1. 定义数据文件路径
const DATA_FILE = path.join(__dirname, "device_data.json");

// 2. 初始化纯数据存储对象
let deviceData = {};

// 3. 服务器启动时读取本地文件
if (fs.existsSync(DATA_FILE)) {
  try {
    const fileContent = fs.readFileSync(DATA_FILE, "utf8");
    deviceData = JSON.parse(fileContent);
    // 服务器刚启动时，所有设备肯定都是离线状态，重置一下
    for (const imei in deviceData) {
      deviceData[imei].connected = false;
      // 确保历史记录数组存在，防止旧数据报错
      if (!deviceData[imei].smsHistory) deviceData[imei].smsHistory = [];
      if (!deviceData[imei].callHistory) deviceData[imei].callHistory = [];
    }
  } catch (error) {
    console.error("读取本地数据失败，将创建新数据:", error);
    deviceData = {};
  }
}

// 4. 定义一个通用的【异步非阻塞】保存数据的函数，并增加写入锁防止高并发下数据错乱
let isWriting = false;
let needsWriteAgain = false;

function saveData() {
  // 如果上一个写入操作还未完成，就标记一下，然后直接返回
  // 这样可以有效合并高频的写入请求，防止事件堆积
  if (isWriting) {
    needsWriteAgain = true;
    return;
  }

  isWriting = true;
  const dataToWrite = JSON.stringify(deviceData, null, 2);

  // 使用异步的 writeFile，让服务器在写入文件的同时可以继续处理其他请求
  fs.writeFile(DATA_FILE, dataToWrite, "utf8", (err) => {
    isWriting = false; // 写入完成，释放锁
    if (err) {
      console.error("【错误】异步保存数据到本地失败:", err);
    }
    // 如果在写入期间有新的保存请求，则立即开始下一次写入
    if (needsWriteAgain) {
      needsWriteAgain = false;
      saveData();
    }
  });
}

const userPool = new Map(); // 原有的内存 WebSocket 池

// 存储任务执行结果
const taskResults = new Map();

// ==== 架构优化 1/4：引入前端 Web 专属的实时推送池 ====
const webClients = new Set();
function broadcastToWeb(type, payload) {
  const msg = JSON.stringify({ type, payload });
  for (const client of webClients) {
    if (client.readyState === WebSocket.OPEN) {
      client.send(msg);
    }
  }
}


// ================= HTTP 接口：处理前端的数据请求 =================

// 提供给前端拉取历史短信的 HTTP 接口 (按 IMEI 和 手机号 隔离)
app.get("/api/sms-history", authenticateToken, (req, res) => {
  const { imei, phone } = req.query;
  if (!imei || !deviceData[imei]) {
    return res.json({ success: true, data: [] });
  }
  let history = deviceData[imei].smsHistory || [];
  
  // 只返回与当前卡号匹配的短信
  if (phone) {
    history = history.filter(item => item.receiver === phone || !item.receiver);
  }
  // 按照时间倒序排列（最新的在前面），这通常是前端希望的展示方式
  const sortedHistory = [...history].reverse(); 
  res.json({ success: true, data: sortedHistory });
});

// ==== 新增：提供给前端双端删除的 HTTP 接口 ====
app.post("/api/sms-history/delete", authenticateToken, (req, res) => {
  const { imei, msgIds } = req.body;
  if (imei && msgIds && Array.isArray(msgIds) && deviceData[imei]) {
    if (deviceData[imei].smsHistory) {
      // 过滤掉要求删除的 msg_id
      deviceData[imei].smsHistory = deviceData[imei].smsHistory.filter(
        sms => !msgIds.includes(sms.msg_id)
      );
      saveData(); // 写入本地文件保存更改
    }
  }
  res.json({ success: true, message: "删除成功" });
});

// 提供给前端拉取来电记录的 HTTP 接口 (按 IMEI 和 手机号 隔离)
app.get("/api/call-history", authenticateToken, (req, res) => {
  const { imei, phone } = req.query;
  if (!imei || !deviceData[imei]) {
    return res.json({ success: true, data: [] });
  }
  let history = deviceData[imei].callHistory || [];
  
  // 只返回与当前卡号匹配的记录
  if (phone) {
    history = history.filter(item => item.receiver === phone || !item.receiver);
  }
  // 按照时间倒序排列
  const sortedHistory = [...history].reverse();
  res.json({ success: true, data: sortedHistory });
});

// ==== 新增：提供给前端双端删除来电记录的 HTTP 接口 ====
app.post("/api/call-history/delete", authenticateToken, (req, res) => {
  const { imei, recordIds } = req.body;
  if (imei && recordIds && Array.isArray(recordIds) && deviceData[imei]) {
    if (deviceData[imei].callHistory) {
      // 过滤掉要求删除的 record_id
      deviceData[imei].callHistory = deviceData[imei].callHistory.filter(
        call => !recordIds.includes(call.record_id)
      );
      saveData();
    }
  }
  res.json({ success: true, message: "删除成功" });
});

// ==== 新增：专属的拉取录音记录 API ====
app.get("/api/record-history", authenticateToken, (req, res) => {
  const { imei } = req.query;
  if (!imei || !deviceData[imei]) {
    return res.json({ success: true, data: [] });
  }
  const history = deviceData[imei].recordHistory || [];
  const sortedHistory = [...history].reverse();
  res.json({ success: true, data: sortedHistory });
});

// ==== 新增：专属的删除录音记录 API ====
app.post("/api/record-history/delete", authenticateToken, (req, res) => {
  const { imei, ids } = req.body; 
  if (imei && ids && Array.isArray(ids) && deviceData[imei]) {
    if (deviceData[imei].recordHistory) {
      // 过滤掉要求删除的 record_id
      deviceData[imei].recordHistory = deviceData[imei].recordHistory.filter(
        record => !ids.includes(record.record_id)
      );
      saveData();
    }
  }
  res.json({ success: true, message: "删除成功" });
});

// ==== 新增：提供给前端获取设备动态配置的接口 ====
app.get("/api/device-config", authenticateToken, (req, res) => {
  const { imei } = req.query;
  const config = deviceData[imei]?.config || {};
  res.json({ success: true, data: config });
});

// ================= [新增] 严格还原 util_format 的提取算法 =================
function extractSmsContent(content, configObj) {
    if (configObj.PROCESS_VERIFY_CODE === false) return { isVerify: false, code: content };
    const keywords = configObj.SMS_KEYWORD_LIST || ["验证码", "取件码", "随机码", "密码"];
    let kPos = [];
    for (let kw of keywords) {
        let s = content.indexOf(kw);
        while (s !== -1) {
            kPos.push(s);
            s = content.indexOf(kw, s + 1);
        }
    }
    if (kPos.length === 0) return { isVerify: false, code: content };

    let candidates = [];
    const regex = /\d{4,6}/g;
    let match;
    while ((match = regex.exec(content)) !== null) {
        const str = match[0];
        const s = match.index;
        const e = s + str.length;
        let minDist = 9999;
        for (let p of kPos) {
            const dist = Math.max(0, Math.max(p - e, s - (p + 3)));
            if (dist < minDist) minDist = dist;
        }
        if (minDist <= 20) { candidates.push({ str, dist: minDist, len: str.length }); }
    }
    if (candidates.length === 0) return { isVerify: true, code: "未提取到验证码\n" + content };
    candidates.sort((a, b) => { if (a.dist === b.dist) return b.len - a.len; return a.dist - b.dist; });
    return { isVerify: true, code: candidates[0].str };
}

// 需要认证的路由: 获取所有设备列表（包含离线）
app.get("/userPool", authenticateToken, (req, res) => {
  // Object.values(deviceData) 会返回一个包含所有设备对象的数组
  // 我们只挑选前端需要展示的字段返回，减小网络传输包大小
  const users = Object.values(deviceData).map(device => ({
    imei: device.imei,
    phone: device.phone,
    connected: device.connected,
    lastSeen: device.lastSeen,
  }));
  res.json(users);
});

// 执行任务接口
app.post("/executeTask", authenticateToken, async (req, res) => {
  const { imei, task, ...rest } = req.body;

  if (!imei || !task) {
    return res.status(400).json({
      success: false,
      message: "缺少必要参数",
    });
  }

  const user = userPool.get(imei);
  // 加入设备离线拦截
  if (!user || !deviceData[imei]?.connected) {
    return res.status(404).json({
      success: false,
      message: "用户未连接或已离线",
    });
  }

  const taskId = Date.now().toString();

  const taskPromise = new Promise((resolve, reject) => {
    const timeout = setTimeout(() => {
      taskResults.delete(taskId);
      reject(new Error("任务执行超时"));
    }, 30000);

    taskResults.set(taskId, {
      resolve,
      reject,
      timeout,
    });
  });

  try {
    user.ws.send(
      JSON.stringify({
        type: "task",
        taskId,
        task,
        ...rest,
      })
    );

    const result = await taskPromise;

    res.json({
      success: true,
      taskId,
      result,
    });
  } catch (error) {
    console.log(error);
    res.status(500).json({
      success: false,
      message: error.message,
    });
  }
});

// ================= 通用 Webhook 模板渲染引擎 (带重试与ACK通知) =================
const axios = require('axios'); // 使用 axios 替换 fetch 增强网络稳定性

async function executeWebhooks(webhooks, title, contentText, contentHtml, wsClient, msgId, extOpts = {}) {
    if (!webhooks || !Array.isArray(webhooks)) return;
    
    console.log(`\n[${new Date().toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai' })}] [引擎启动] 任务ID: ${msgId} | 即将分发至 ${webhooks.length} 个渠道`);

    // 使用 Promise.all 并发极速下发所有渠道，极大提升多渠道推送速度
    const promises = webhooks.map(async (hook) => {
        let pushSuccess = false;
        let attempt = 1;
        
        let cText = contentText || "";
        let cHtml = contentHtml || "";
        let hookTitle = title || "";
        let hookChannel = "";

        if (hook.url.includes("ntfy")) hookChannel = "ntfy";
        else if (hook.url.includes("notifyme")) hookChannel = "notifyme";
        else if (hook.url.includes("pushplus")) hookChannel = "pushplus";
        else if (hook.url.includes("gotify")) hookChannel = "gotify";

        // 多态格式匹配逻辑 (仅针对短信)
        if (extOpts.isSms && extOpts.fmtObj) {
            const isFmt2 = (extOpts.fmt2Channels || []).includes(hookChannel);
            const fmtType = isFmt2 ? 2 : 1;

            if (fmtType === 0) { cText = extOpts.fmtObj.fmt0_text; cHtml = extOpts.fmtObj.fmt0_html; }
            else if (fmtType === 1) { cText = extOpts.fmtObj.fmt1_text; cHtml = extOpts.fmtObj.fmt1_html; }
            else { cText = extOpts.fmtObj.fmt2_text; cHtml = extOpts.fmtObj.fmt2_html; }

            if (hookChannel === "pushplus") {
                if (extOpts.isVerify && /^\d+$/.test(extOpts.code)) {
                    hookTitle = extOpts.code;
                } else {
                    hookTitle = "短信通知";
                }
            } else {
                hookTitle = extOpts.sender; // 按照要求，notifyme等渠道的通知标题为发件号码
            }
        }

        const t_url = encodeURIComponent(hookTitle);
        const cT_url = encodeURIComponent(cText);
        const t_json = hookTitle.replace(/"/g, '\\"').replace(/\n/g, '\\n').replace(/\r/g, '');
        const cH_json = cHtml.replace(/"/g, '\\"').replace(/\n/g, '\\n').replace(/\r/g, '');
        const cT_json = cText.replace(/"/g, '\\"').replace(/\n/g, '\\n').replace(/\r/g, '');

        const t_clean = hookTitle.replace(/\n/g, ' ').replace(/\r/g, '');
        const cT_clean = cText.replace(/\n/g, ' ').replace(/\r/g, '');

        let url = hook.url.replace(/\{\{title\}\}/g, t_url).replace(/\{\{contentText\}\}/g, cT_url);
        let options = { method: hook.method || "GET", headers: {} };

        // 修复 headers 未替换占位符的问题（导致 ntfy 内容变成 {{title}}）
        if (hook.headers) {
            for (const [k, v] of Object.entries(hook.headers)) {
                if (typeof v === 'string') {
                    let replacedHeader = v.replace(/\{\{title\}\}/g, t_clean).replace(/\{\{contentText\}\}/g, cT_clean);
                    // 解决 Node.js axios 发送包含中文的 Header 时报错 ERR_INVALID_CHAR
                    if (/[^\x00-\x7F]/.test(replacedHeader) && hookChannel === "ntfy") {
                        replacedHeader = `=?UTF-8?B?${Buffer.from(replacedHeader).toString('base64')}?=`;
                    }
                    options.headers[k] = replacedHeader;
                } else {
                    options.headers[k] = v;
                }
            }
        }

        if (hook.method && hook.method.toUpperCase() !== "GET" && hook.body) {
            const isJson = options.headers['Content-Type']?.includes('json') || options.headers['content-type']?.includes('json');
            if (isJson) {
                let rawBodyStr = hook.body.replace(/\{\{title\}\}/g, t_json).replace(/\{\{contentHtml\}\}/g, cH_json).replace(/\{\{contentText\}\}/g, cT_json);
                try { options.data = JSON.parse(rawBodyStr); } 
                catch (e) { options.data = rawBodyStr; }
            } else {
                options.data = hook.body.replace(/\{\{title\}\}/g, hookTitle).replace(/\{\{contentHtml\}\}/g, cHtml).replace(/\{\{contentText\}\}/g, cText);
            }
        }

        const safeUrl = url.split('?')[0]; // 用于隐藏 token 打日志

        // 尝试最多两次
        while (attempt <= 2 && !pushSuccess) {
            try {
                console.log(`[${new Date().toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai' })}] [推送尝试 ${attempt}/2] -> ${safeUrl}`);
                const response = await axios({ url: url, method: options.method, headers: options.headers, data: options.data, timeout: 15000 });
                
                if (response.status >= 200 && response.status < 400) {
                    console.log(`[${new Date().toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai' })}] [✅ 推送成功] -> ${safeUrl} | 状态码: ${response.status}`);
                    pushSuccess = true;
                } else {
                    console.error(`[⚠️ 推送异常] -> ${safeUrl} | 状态码: ${response.status} - 尝试重推`);
                    attempt++;
                }
            } catch (err) {
                const status = err.response ? err.response.status : '网络故障';
                console.error(`[❌ 推送失败] -> ${safeUrl} | 状态码: ${status} | 报错: ${err.message}`);
                attempt++;
            }
        }

        // 下发信号给设备端
        if (wsClient && wsClient.readyState === WebSocket.OPEN) {
            wsClient.send(JSON.stringify({
                type: "push_ack",
                msg_id: msgId,
                url: hook.url, // 用原始配置的URL对应设备端的映射
                success: pushSuccess
            }));
            console.log(`[${new Date().toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai' })}] [ACK 下发] 已告知设备端: ${hook.url} 结果: ${pushSuccess ? "成功" : "彻底失败，交由设备兜底"}`);
        }
    });

    await Promise.all(promises);
}
// ================= WebSocket 核心逻辑：处理设备连接与消息上报 =================

wss.on("connection", (ws) => {
  ws.on("ping", (data) => {
    const user = Array.from(userPool.entries()).find(([_, u]) => u.ws === ws);
    if (user) {
      const imei = user[0];
      if (deviceData[imei]) {
         deviceData[imei].lastSeen = Date.now();
      }
    }
  });

  ws.on("message", (message) => {
    try {
      const data = JSON.parse(message.toString());

      switch (data.type) {
        case "web_client_login":
          // 标记该连接为前端网页端（Vue），并加入推送池
          webClients.add(ws);
          break;

        case "online":
          if (data.phone && data.imei && data.config) {
             // 1. 将 WebSocket 实例加入内存池，这是接收下发任务和判定在线的核心
             userPool.set(data.imei, { ws: ws, phone: data.phone });
             
             // 2. 如果是全新设备，初始化其本地存储结构
             if (!deviceData[data.imei]) {
                 deviceData[data.imei] = {
                     imei: data.imei, phone: data.phone,
                     smsHistory: [], callHistory: [], recordHistory: [], config: {}
                 };
             }
             
             // 3. 更新状态为在线，刷新存活时间，并保存配置
             deviceData[data.imei].phone = data.phone;
             deviceData[data.imei].connected = true;
             deviceData[data.imei].lastSeen = Date.now();
             deviceData[data.imei].config = data.config;
             
             saveData(); // 持久化保存
             console.log(`[同步完成] 设备 ${data.imei} 上线且全量配置已更新`);

             // ==== 架构优化：向前端推送设备已上线状态 ====
             broadcastToWeb("device_status", { 
                 imei: data.imei, 
                 phone: data.phone, 
                 connected: true,
                 lastSeen: deviceData[data.imei].lastSeen
             });
          }
          break;
          
        case "event": {
          let eventImei = data.imei;
          if (!eventImei) {
            for (const [k, u] of userPool.entries()) {
              if (u.ws === ws) { eventImei = k; break; }
            }
          }

          // 收到事件后，立刻下发收到信号，取消设备端的 3 秒全量兜底定时器
          ws.send(JSON.stringify({ type: "push_ack", msg_id: data.msg_id, success: true }));

          console.log(`\n[${new Date().toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai' })}] [事件处理] 收到设备原始事件上报 - IMEI: ${eventImei}, 事件类型: ${data.event}`);
          const device = deviceData[eventImei];
          if (!device || !device.config) {
              console.log(`[事件拦截] 找不到设备或配置 - IMEI: ${eventImei}`);
              break;
          }
          const timeStr = new Date().toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai' });
          let title = "设备通知", cText = "", cHtml = "";

          if (data.event === "sms") {
              // ==== 流程优化：该事件已在 sms_report 阶段抢先处理，此处仅打印日志并忽略，防止重复推送 ====
              console.log(`[${new Date().toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai' })}] [流程优化] 忽略来自设备端的 [event:sms] 推送请求，因其已在 [sms_report] 阶段被抢先处理。`);
          } else if (data.event === "call") {
              const myNum = device.phone || "未知号码";
              title = "来电通知";
              cText = `${data.data.phone}\n${data.data.action}\n${myNum}`;
              cHtml = `${data.data.phone}<br>${data.data.action}<br>${myNum}`;

              if (typeof executeWebhooks === "function") {
                  executeWebhooks(device.config.webhooks, title, cText, cHtml, ws, data.msg_id, { isSms: false });
              }
          }
          break;
        }

        case "task_result":
          // 处理任务执行结果
          if (data.taskId && data.result) {
            const task = taskResults.get(data.taskId);
            if (task) {
              clearTimeout(task.timeout);
              task.resolve(data.result);
              taskResults.delete(data.taskId);
            }
          }
          break;
        
        case "call":
        case "call_report":
          // ✅ 关键修复：即使设备漏传 imei，也能从 WebSocket 连接池中强行找回
          let callImei = data.imei;
          if (!callImei) {
            for (const [k, u] of userPool.entries()) {
              if (u.ws === ws) { callImei = k; break; }
            }
          }
          
          console.log(`\n[状态] 收到设备来电上报 (call_report) - IMEI: ${callImei}`);
          
          if (callImei && deviceData[callImei]) {
            const now = new Date();
            const formattedTime = `${now.getFullYear()}/${String(now.getMonth() + 1).padStart(2, '0')}/${String(now.getDate()).padStart(2, '0')}，${String(now.getHours()).padStart(2, '0')}:${String(now.getMinutes()).padStart(2, '0')}:${String(now.getSeconds()).padStart(2, '0')}`;
            
            const recordId = Date.now().toString() + Math.floor(Math.random() * 1000);
            deviceData[callImei].callHistory.push({
              record_id: recordId,
              receiver: deviceData[callImei].phone,
              caller: data.caller || data.phone || "未知号码",
              action: data.action || "来电",
              time: formattedTime
            });
            
            if (deviceData[callImei].callHistory.length > 2000) {
              deviceData[callImei].callHistory.shift();
            }
            saveData();
            console.log(`[成功] 已保存来电记录 - 号码: ${data.caller || data.phone || "未知号码"}`);
            
            // ==== 架构优化 2/4：向前端推送来电，实现页面无刷新实时响应 ====
            broadcastToWeb("new_call", deviceData[callImei].callHistory[deviceData[callImei].callHistory.length - 1]);
            if (data.msg_id) {
               ws.send(JSON.stringify({ type: "ack", msg_id: data.msg_id })); // 触发设备端丢弃队列缓存
            }
          }
          break;

        // 处理设备上报的新短信 (兼容 sms_report 和 sms)
        case "sms_report":
        case "sms":
          if (data.imei && deviceData[data.imei]) {
            const msgId = data.msg_id || (Date.now().toString() + Math.floor(Math.random() * 1000));
            // 检查是否已经存在该 msg_id（防止重复插入）
            const exists = deviceData[data.imei].smsHistory.find(s => s.msg_id === msgId);
            if (!exists) {
              const newSms = {
                msg_id: msgId,
                receiver: data.receiver || deviceData[data.imei].phone,
                sender: data.sender,
                content: data.content,
                time: data.time || new Date().toLocaleString()
              };
              deviceData[data.imei].smsHistory.push(newSms);
              
              // （可选）只保留最近的2000条记录，防止文件无限变大
              if (deviceData[data.imei].smsHistory.length > 2000) {
                 deviceData[data.imei].smsHistory.shift(); 
              }
              
              saveData(); // 写入本地文件
              console.log(`[${new Date().toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai' })}] 收到新短信并已保存 - IMEI: ${data.imei}, Phone: ${deviceData[data.imei].phone}`);
              
              // ==== 架构优化 3/4：向前端推送短信，实现秒级展示 ====
              broadcastToWeb("new_sms", newSms);

              // ==== 流程优化：收到短信后，不再等待设备二次上报 event，立即触发 Webhook 推送 ====
              const device = deviceData[data.imei];
              if (device && device.config && device.config.webhooks) {
                  console.log(`[${new Date().toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai' })}] [流程优化] 收到短信后立即触发 Webhook - IMEI: ${data.imei}, Phone: ${deviceData[data.imei].phone}`);
                  const timeStr = new Date().toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai' });
                  const smsText = data.content || "";
                  const sender = data.sender || "未知号码";
                  const myNum = device.phone || "未知号码";

                  const { isVerify, code } = extractSmsContent(smsText, device.config);

                  if (!isVerify && device.config.FORWARD_NORMAL_SMS === false) {
                      console.log(`[短信拦截] 普通短信已设为不转发: ${smsText.substring(0, 15)}...`);
                  } else {
                      const extractedContent = isVerify ? code : smsText;
                      const fmtObj = {
                          fmt0_text: `${smsText}\n\n发件号码: ${sender}\n\n接收时间: ${timeStr}\n\n#SMS`,
                          fmt0_html: `${smsText.replace(/\n/g, '<br>')}<br><br>发件号码: ${sender}<br><br>接收时间: ${timeStr}<br><br>#SMS`,
                          fmt1_text: `${extractedContent}\n${myNum}`,
                          fmt1_html: `${extractedContent.replace(/\n/g, '<br>')}<br>${myNum}`,
                          fmt2_text: `${extractedContent}`,
                          fmt2_html: `${extractedContent.replace(/\n/g, '<br>')}`
                      };

                      if (typeof executeWebhooks === "function") {
                          executeWebhooks(device.config.webhooks, sender, null, null, ws, msgId, {
                              isSms: true, fmtObj, fmt2Channels: device.config.FORMAT2_CHANNELS || [],
                              isVerify: isVerify, code: code, sender: sender
                          });
                      }
                  }
              }

              if (data.msg_id) {
                 ws.send(JSON.stringify({ type: "ack", msg_id: data.msg_id })); // 明确确认，防止设备重发
              }
            }
          }
          break;
        
        // ✅ [新增] 在 switch 语句内部加入 CALL_CHECK 处理
        case "CALL_CHECK":
          if (data.number) {
            // 【还原点1】：严格校验：如果包含任何非数字字符，直接拦截报错并打印日志
            if (/[^\d]/.test(data.number)) {
                console.log(`拦截非法请求: ${data.number}`);
                ws.send(JSON.stringify({
                    type: "WS_CMD_CALL_ACTION",
                    action: "CHECK_RESULT",
                    text: "查询异常: 包含非法字符"
                }));
                break;
            }

            // 替代了原来的 "收到请求 URL: /check..."
            console.log(`收到设备请求验证号码: ${data.number}`);
            
            if (isQuerying) {
                console.log(`并发拦截: 正在处理其他号码，拒绝请求 ${data.number}`);
                ws.send(JSON.stringify({
                    type: "WS_CMD_CALL_ACTION",
                    action: "CHECK_RESULT",
                    text: "服务器繁忙，请稍后再试"
                }));
                break;
            }

            isQuerying = true;
            queryPhone(data.number).then(dataObj => {
                isQuerying = false;
                
                // 【还原点2】：服务端美化日志输出 (这部分之前已经包含了)
                const isPersonal = /^1[3-9]\d{9}$/.test(data.number);
                const phoneCategory = isPersonal ? "11位个人号码" : "非个人号码";
                const typeMap = { "spam": "骚扰/诈骗/推销", "marketing": "广告/营销/中介", "business": "快递/外卖/业务", "normal": "正常/暂无标记", "unknown": "未知", "error": "查询异常" };
                const markStr = typeMap[dataObj.type] || dataObj.type;
                
                let location = "未知";
                if (dataObj.text) {
                    const locMatch = dataObj.text.match(/(北京|上海|天津|重庆|河北|山西|辽宁|吉林|黑龙江|江苏|浙江|安徽|福建|江西|山东|河南|湖北|湖南|广东|海南|四川|贵州|云南|陕西|甘肃|青海|台湾|内蒙古|广西|西藏|宁夏|新疆|香港|澳门)[^\s]{0,5}(市|省|区)?\s?([\u4e00-\u9fa5]{2,5}市)?/);
                    if (locMatch) location = locMatch[0].trim();
                }
                console.log(`检测结果：${data.number}  [${phoneCategory}]  ${markStr}  ${location}`);

                ws.send(JSON.stringify({
                    type: "WS_CMD_CALL_ACTION",
                    action: "CHECK_RESULT",
                    text: dataObj.text || "未抓取到有效内容"
                }));
            }).catch(e => {
                isQuerying = false;
                ws.send(JSON.stringify({
                    type: "WS_CMD_CALL_ACTION",
                    action: "CHECK_RESULT",
                    text: "查询异常"
                }));
            });
          }
          break;
          
        default:
          console.log("未知的消息类型:", data.type);
          ws.send(
            JSON.stringify({
              type: "error",
              message: "未知的消息类型",
            })
          );
      }
    } catch (error) {
      console.log("消息解析或处理错误:", error.message);
      // 取消回传 message 原文，防止 proxy_http 图片发送时控制台卡死
      ws.send(
        JSON.stringify({
          type: "error",
          message: "消息格式或逻辑处理错误",
        })
      );
    }
  });

  // 处理连接关闭
  ws.on("close", () => {
    for (const [imei, user] of userPool.entries()) {
      if (user.ws === ws) {
        userPool.delete(imei); // 从内存清理 socket
        if (deviceData[imei]) {
            deviceData[imei].connected = false; // 标记离线
            saveData(); // <--- 写入本地文件
            broadcastToWeb("device_status", { imei, connected: false });
        }
        console.log(`用户已断开连接 - IMEI: ${imei}`);
        break;
      }
    }
  });

  ws.on("close", () => webClients.delete(ws)); // 清理前端断开的连接

  // 发送欢迎消息
  ws.send(
    JSON.stringify({
      type: "welcome",
      message: "欢迎连接到服务器",
    })
  );
});

// 添加WebSocket服务器错误处理
wss.on("error", (error) => {
  console.error("WebSocket服务器错误:", error);
});

// === 百度 ASR 配置 ===
const BAIDU_API_KEY = '7Vbeo4jYDnc5G7aUu2QK7yeZ';
const BAIDU_SECRET_KEY = 'mS79Iuh7jnYfVm4wyOsGuCCitvVEZecx';
let baiduAccessToken = '';

// === 百度短语音识别 (获取 Token) ===
const baiduTokenCache = {}; 
async function getDynamicBaiduToken(ak, sk) {
    const cacheKey = ak + sk;
    if (baiduTokenCache[cacheKey] && baiduTokenCache[cacheKey].expires > Date.now()) {
        return baiduTokenCache[cacheKey].token;
    }
    try {
        const res = await axios.post(`https://aip.baidubce.com/oauth/2.0/token?grant_type=client_credentials&client_id=${ak}&client_secret=${sk}`);
        baiduTokenCache[cacheKey] = {
            token: res.data.access_token,
            expires: Date.now() + 25 * 24 * 60 * 60 * 1000 // 缓存25天
        };
        return res.data.access_token;
    } catch (e) { 
        console.error("获取百度Token失败:", e.message); 
        return null; 
    }
}

async function convertAudioToText(amrFilePath, ak, sk) {
    const token = await getDynamicBaiduToken(ak, sk);
    if (!token) return "Token获取失败，请检查配置的 Key 和 Secret 是否正确";
    
    try {
        // 【新增安全校验】：防止空文件或文件不存在导致崩溃
        if (!fs.existsSync(amrFilePath)) return "未找到音频文件";
        const fileSize = fs.statSync(amrFilePath).size;
        if (fileSize === 0) return "音频文件为空";

        const audioData = fs.readFileSync(amrFilePath).toString('base64');
        const res = await axios.post('https://vop.baidu.com/server_api', {
            format: 'amr', rate: 8000, channel: 1, cuid: 'air724ug',
            token: token, speech: audioData, len: fileSize
        }, { headers: { 'Content-Type': 'application/json' } });
        
        return res.data.err_no === 0 ? res.data.result[0] : `识别失败: ${res.data.err_msg}`;
    } catch (e) { 
        console.error("百度API请求异常:", e.message);
        return "语音转写服务网络异常"; 
    }
}

const puppeteer = require("puppeteer-core");
const { exec } = require('child_process');

// 填入你设备真实的 Chromium 路径。如果是 N1 填 /usr/bin/chromium，如果是玩客云请改为 /usr/bin/chromium-browser
const CHROME_PATH = "/usr/bin/chromium"; 

let globalBrowser = null;
let isQuerying = false; // 简单的请求锁，防止设备过载
const sleep = (ms) => new Promise(resolve => setTimeout(resolve, ms));

async function getBrowser() {
    if (globalBrowser) {
        try {
            await globalBrowser.version();
            return globalBrowser;
        } catch (e) {
            console.log("浏览器已断开，准备重启...");
            globalBrowser = null;
        }
    }

    console.log("正在启动无头浏览器...");
    // 启动前保留杀除僵尸进程的优良传统，防止内存暴涨
    exec('killall -9 chromium-browser chromium', () => {});
    await sleep(1000);

    globalBrowser = await puppeteer.launch({
        executablePath: CHROME_PATH,
        headless: "new",
        args: [
            "--no-sandbox",
            "--disable-setuid-sandbox",
            "--disable-dev-shm-usage",
            "--disable-gpu",
            "--no-zygote",
            "--disable-blink-features=AutomationControlled", 
        ]
    });
    return globalBrowser;
}
getBrowser(); // 启动服务时预热浏览器

// === 号码爬虫引擎 (模拟真人稳定版) ===
async function queryPhone(phone, retryCount = 0) {
    const browser = await getBrowser();
    const page = await browser.newPage(); // 每次开启独立新页面，防止状态污染

    try {
        await page.setUserAgent("Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.0 Mobile/15E148 Safari/604.1");
        await page.setViewport({ width: 375, height: 812, isMobile: true });

        console.log(`[${new Date().toLocaleTimeString()}] 正在查询引擎检索: ${phone} (尝试次数: ${retryCount + 1})`);

        await page.goto("https://mhaoma.baidu.com/pages/search-page/search-page", {
            waitUntil: "domcontentloaded",
            timeout: 15000
        });

        const pageContent = await page.content();
        if (pageContent.includes("验证码") || pageContent.includes("安全验证")) {
            await page.screenshot({ path: 'public/captcha_hit.png' });
            throw new Error("DETECTED_CAPTCHA");
        }

        await page.waitForSelector("input", { timeout: 8000 });
        await page.click("input"); 
        await page.type("input", phone, { delay: 120 });
        
        await page.keyboard.press("Enter");
        
        // 【还原点3】：加上这句日志
        console.log("已提交查询...");

        await sleep(2500); 

        const result = await page.evaluate(() => {
            const bodyText = document.body.innerText;
            let type = "unknown";

            if (bodyText.includes("骚扰") || bodyText.includes("诈骗") || bodyText.includes("推销")) {
                type = "spam";
            } else if (bodyText.includes("广告") || bodyText.includes("营销") || bodyText.includes("房产中介")) {
                type = "marketing";
            } else if (bodyText.includes("快递") || bodyText.includes("外卖") || bodyText.includes("送餐")) {
                type = "business"; 
            } else if (bodyText.includes("正常") || bodyText.includes("安全") || bodyText.includes("暂无标记") || bodyText.includes("暂无更多内容")) {
                type = "normal"; 
            }

            return {
                text: bodyText.slice(0, 300).replace(/\s+/g, ' '), 
                type: type,
                timestamp: new Date().getTime()
            };
        });

        return result;

    } catch (err) {
        console.error(`查询失败: ${err.message}`);
        
        if (retryCount < 1 && err.message !== "DETECTED_CAPTCHA") {
            try { await page.close(); } catch(e) {}
            console.log("3秒后尝试重试...");
            await sleep(3000);
            return await queryPhone(phone, retryCount + 1);
        }

        if (!page.isClosed()) {
            await page.screenshot({ path: 'public/error_debug.png' }).catch(() => {});
        }
        
        return { type: "error", error: err.message, text: "未抓取到有效内容" };
    } finally {
        if (page && !page.isClosed()) {
            await page.close().catch(e => {
                console.log("页面关闭异常，标记浏览器实例阵亡");
                globalBrowser = null; 
            });
        }
    }
}
// === 录音上传接口处理===



// === 真正的异步非阻塞上传接口 (原生二进制直传 + 并发极速翻译) ===
const uploadHandler = async (req, res) => {
    let imei = req.headers['x-device-imei'];
    const msgId = req.headers['x-msg-id'] || ("upload_" + Date.now());
    const phone = req.headers['x-caller-phone'] || "未知号码";

    if (!imei) {
        const onlineImeis = Object.keys(deviceData).filter(k => deviceData[k].connected);
        if (onlineImeis.length > 0) imei = onlineImeis[0];
    }

    if (!req.body || !req.body.length) {
        return res.status(400).send({ success: false, message: "未接收到录音二进制流" });
    }

    // 【1. 秒回设备，防止死锁】
    res.send({ success: true, message: "文件已接收，后台处理中" });

    // 【2. 使用自执行异步函数和 try-catch 包裹后台任务，绝对防止 Node.js 服务崩溃】
    (async () => {
        let recordId = Date.now().toString() + Math.floor(Math.random() * 1000);
        
        try {
            const uploadDir = path.join(__dirname, 'public', 'records'); 
            if (!fs.existsSync(uploadDir)) fs.mkdirSync(uploadDir, { recursive: true });

            const filenameBase = Date.now() + '_' + Math.floor(Math.random() * 1000);
            const amrPath = path.join(uploadDir, filenameBase + '.amr');
            const mp3Filename = filenameBase + '.mp3';
            const mp3Path = path.join(uploadDir, mp3Filename);

            // 直接写入 AMR 原生文件
            fs.writeFileSync(amrPath, req.body);

            // 占位写入历史记录
            if (imei && deviceData[imei]) {
                const now = new Date();
                const formattedTime = `${now.getFullYear()}/${String(now.getMonth() + 1).padStart(2, '0')}/${String(now.getDate()).padStart(2, '0')}，${String(now.getHours()).padStart(2, '0')}:${String(now.getMinutes()).padStart(2, '0')}:${String(now.getSeconds()).padStart(2, '0')}`;
                if (!deviceData[imei].recordHistory) deviceData[imei].recordHistory = [];
                deviceData[imei].recordHistory.push({
                    record_id: recordId, 
                    phone: phone, 
                    time: formattedTime,
                    audioUrl: `/records/${mp3Filename}`, 
                    content: "🎤 录音保存成功，AI 正在极速翻译...", 
                    isVerifyCode: false
                });
                saveData();
            }

            // 任务 A: 后台静默转码 MP3 供网页播放
            exec(`ffmpeg -y -i ${amrPath} ${mp3Path}`, (err) => {
                if (err) {
                    // 增强错误提示，排查设备是否缺失 ffmpeg 组件
                    console.error(`[FFmpeg 转码警告] 转码失败，前端可能无法直接播放。请检查服务器是否安装了 ffmpeg。`);
                } else {
                    console.log(`[音频转码] 录音转码完成: ${mp3Filename}`);
                }
            });

            // 任务 B: 立即将原生的 AMR 送给百度 ASR 翻译（不需要等 FFmpeg）
            const deviceConf = deviceData[imei]?.config || {};
            const ak = deviceConf.asrKey || '7Vbeo4jYDnc5G7aUu2QK7yeZ';
            const sk = deviceConf.asrSecret || 'mS79Iuh7jnYfVm4wyOsGuCCitvVEZecx';
            
            let translatedText = await convertAudioToText(amrPath, ak, sk);
            
            // 容错处理：过滤掉百度奇怪的报错（太短或噪音）
            if (translatedText.includes("speech quality error") || translatedText.includes("short")) {
                translatedText = "（录音时间太短或全是杂音，无法识别有效文字）";
            }

            const isVerifyCode = translatedText.includes("验证码");
            if (isVerifyCode) console.log(`[🔔 重要通知] 提取到语音验证码: ${translatedText}`);

            // 更新翻译结果
            if (imei && deviceData[imei] && deviceData[imei].recordHistory) {
                const targetRecord = deviceData[imei].recordHistory.find(r => r.record_id === recordId);
                if (targetRecord) {
                    targetRecord.content = translatedText;
                    targetRecord.isVerifyCode = isVerifyCode;
                    saveData();
                    console.log(`[成功] 极速翻译完成: ${translatedText}`);

                    // ==== 架构优化 4/4：极速翻译完成后通知前端立刻渲染文字 ====
                    if (typeof broadcastToWeb === "function") {
                        broadcastToWeb("new_record", targetRecord);
                    }
                }
            }

            // ==========================================================
            // ✅ 【新增】翻译完成后，触发通用 Webhook 推送
            // ==========================================================
            const myNum = (deviceData[imei] && deviceData[imei].phone) ? deviceData[imei].phone : "未知号码";
            const title = "录音通知";
            const cText = `${phone}\n${translatedText}\n${myNum}`;
            const cHtml = `${phone}<br>${translatedText.replace(/\n/g, '<br>')}<br>${myNum}`;

            // 调用通用模板引擎，加一个 typeof 判断防止函数未定义导致后台任务崩溃
            if (deviceConf.webhooks && typeof executeWebhooks === "function") {
                const wsClientObj = userPool.get(imei);
                const wsClient = wsClientObj ? wsClientObj.ws : null;
                console.log(`[录音通知] 准备下发录音翻译结果至渠道, msgId: ${msgId}`);
                executeWebhooks(deviceConf.webhooks, title, cText, cHtml, wsClient, msgId);
            }
            // ==========================================================

        } catch (error) {
            console.error("[后台录音处理崩溃]", error);
            // 发生严重异常时更新UI状态，防止前端一直卡在"AI 正在极速翻译..."
            if (imei && deviceData[imei] && deviceData[imei].recordHistory) {
                const targetRecord = deviceData[imei].recordHistory.find(r => r.record_id === recordId);
                if (targetRecord) {
                    targetRecord.content = "❌ 录音处理期间服务器发生异常";
                    saveData();
                }
            }
        }
    })();
};

// 监听上传 (使用 express.raw 接收任意二进制流，限制最大 10MB)
app.post('/api/upload_record', express.raw({ type: '*/*', limit: '10mb' }), uploadHandler);
app.post('/record', express.raw({ type: '*/*', limit: '10mb' }), uploadHandler);

// ================= 服务端守护定时任务 =================

// 设置定时检查死连接
const checkInterval = 30000; // 每10秒检查一次
const timeoutDuration = 180000; // 180秒无活动视为离线

setInterval(() => {
  const now = Date.now();
  for (const [imei, user] of userPool.entries()) {
    // 只处理当前还是在线状态的设备，如果已经标记为离线就不重复处理了
    if (deviceData[imei] && deviceData[imei].connected && (now - deviceData[imei].lastSeen > timeoutDuration)) {
      console.log(`用户因超时掉线，状态标记为离线 - IMEI: ${imei}`);
      // 如果ws连接仍然存在，尝试关闭它
      if (user.ws && user.ws.readyState !== WebSocket.CLOSED) {
        user.ws.terminate(); // 强制关闭连接
      }
      deviceData[imei].connected = false; // 标记为离线
      userPool.delete(imei);
      saveData();
    }
  }
}, checkInterval);

// ================= 启动服务器 =================
const PORT = 9527;
server.listen(PORT, () => {
  console.log(`=================================`);
  console.log(`号码爬虫引擎已就绪`);
  console.log(`HTTP 服务器运行在 http://localhost:${PORT}`);
  console.log(`WebSocket 监听在 ws://localhost:${PORT}/websocket`);
  console.log(`=================================`);
});

// ================= 浏览器内存溢出守护 =================
// 定期清理浏览器防止内存泄露 (每1小时)
setInterval(async () => {
    if (globalBrowser && !isQuerying) {
        console.log("执行定时维护：正在重启浏览器实例以释放内存...");
        await globalBrowser.close().catch(() => {});
        globalBrowser = null;
    }
}, 1000 * 60 * 60);
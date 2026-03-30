module(..., package.seeall)
require("util_format")
-- 消息队列
local msg_queue = {}

--- 将 table 转换成 URL 编码字符串
-- @param params (table) 需要转换的 table
-- @return (string) 转换后的 URL 编码字符串
local function urlencodeTab(params)
    local msg = {}
    for k, v in pairs(params) do
        if type(v) ~= "string" then
            v = tostring(v)
        end
        table.insert(msg, string.urlEncode(k) .. "=" .. string.urlEncode(v))
        table.insert(msg, "&")
    end
    table.remove(msg)
    return table.concat(msg)
end

local notify = {
    -- 发送到 notifyme
    ["notifyme"] = function(msg, title)
        if type(config.NOTIFYME_LIST) ~= "table" or #config.NOTIFYME_LIST == 0 then
            return 200, {}, ""
        end
        local header = { ["Content-Type"] = "application/json; charset=utf-8", ["Connection"] = "close" }
        local success_count = 0
        
        for i, cfg in ipairs(config.NOTIFYME_LIST) do
            if cfg.api and cfg.uuid then
                local body = {
                    data = {
                        uuid = cfg.uuid,
                        ttl = 86400,
                        priority = "high",
                        data = {
                            title = title or "通知",
                            body = msg,
                            group = "剪贴板",
                            actionType = 4,
                            bigText = true
                        }
                    }
                }
                
                local code = util_http.fetch(10000, "POST", cfg.api, header, json.encode(body))
                if code and code >= 200 and code < 400 then 
                    success_count = success_count + 1 
                end
                
                -- 【核心优化】：只在“多个同渠道地址之间”强制休眠，最后一个地址发完立刻放行，绝不多等 1 毫秒！
                if i < #config.NOTIFYME_LIST then
                    sys.wait(200)
                end
            end
        end
        
        return success_count > 0 and 200 or 500, {}, ""
    end,
    -- 发送到 ntfy
    ["ntfy"] = function(msg, title)
        if type(config.NTFY_LIST) ~= "table" or #config.NTFY_LIST == 0 then
            return 200, {}, ""
        end
        
        local header = { ["Content-Type"] = "text/plain; charset=utf-8", ["Connection"] = "close" }
        local success_count = 0
        
        for i, api_url in ipairs(config.NTFY_LIST) do
            local code = util_http.fetch(8000, "POST", api_url, header, msg)
            if code and code >= 200 and code < 400 then 
                success_count = success_count + 1 
            end
            
            -- 【核心优化】：同理，最后一个 ntfy 地址发完不休眠
            if i < #config.NTFY_LIST then
                sys.wait(300)
            end
        end
        
        return success_count > 0 and 200 or 500, {}, ""
    end,
    -- 发送到 custom_post
    ["custom_post"] = function(msg)
        if config.CUSTOM_POST_URL == nil or config.CUSTOM_POST_URL == "" then
            log.error("util_notify", "未配置 `config.CUSTOM_POST_URL`")
            return
        end
        if type(config.CUSTOM_POST_BODY_TABLE) ~= "table" then
            log.error("util_notify", "未配置 `config.CUSTOM_POST_BODY_TABLE`")
            return
        end

        local header = { ["content-type"] = config.CUSTOM_POST_CONTENT_TYPE }

        local body = json.decode(json.encode(config.CUSTOM_POST_BODY_TABLE))
        -- 遍历并替换其中的变量
        local function traverse_and_replace(t)
            for k, v in pairs(t) do
                if type(v) == "table" then
                    traverse_and_replace(v)
                elseif type(v) == "string" then
                    t[k] = string.gsub(v, "{msg}", msg)
                end
            end
        end
        traverse_and_replace(body)

        -- 根据 content-type 进行编码, 默认为 application/x-www-form-urlencoded
        if string.find(config.CUSTOM_POST_CONTENT_TYPE, "json") then
            body = json.encode(body)
        else
            body = urlencodeTab(body)
        end

        log.info("util_notify", "POST", config.CUSTOM_POST_URL, config.CUSTOM_POST_CONTENT_TYPE, body)
        return util_http.fetch(nil, "POST", config.CUSTOM_POST_URL, header, body)
    end,
    -- 发送到 telegram
    ["telegram"] = function(msg)
        if config.TELEGRAM_API == nil or config.TELEGRAM_API == "" then
            log.error("util_notify", "未配置 `config.TELEGRAM_API`")
            return
        end
        if config.TELEGRAM_CHAT_ID == nil or config.TELEGRAM_CHAT_ID == "" then
            log.error("util_notify", "未配置 `config.TELEGRAM_CHAT_ID`")
            return
        end

        local header = { ["content-type"] = "application/json" }
        local body = { ["chat_id"] = config.TELEGRAM_CHAT_ID, ["disable_web_page_preview"] = true, ["text"] = msg }
        local json_data = json.encode(body)

        log.info("util_notify", "POST", config.TELEGRAM_API)
        return util_http.fetch(nil, "POST", config.TELEGRAM_API, header, json_data)
    end,
    -- 发送到 gotify
    ["gotify"] = function(msg)
        if config.GOTIFY_API == nil or config.GOTIFY_API == "" then
            log.error("util_notify", "未配置 `config.GOTIFY_API`")
            return
        end
        if config.GOTIFY_TOKEN == nil or config.GOTIFY_TOKEN == "" then
            log.error("util_notify", "未配置 `config.GOTIFY_TOKEN`")
            return
        end

        local url = config.GOTIFY_API .. "/message?token=" .. config.GOTIFY_TOKEN
        local header = { ["Content-Type"] = "application/json; charset=utf-8" }
        local body = { title = config.GOTIFY_TITLE, message = msg, priority = config.GOTIFY_PRIORITY }
        local json_data = json.encode(body)

        log.info("util_notify", "POST", config.GOTIFY_API)
        return util_http.fetch(nil, "POST", url, header, json_data)
    end,
    -- 发送到 pushdeer
    ["pushdeer"] = function(msg)
        if config.PUSHDEER_API == nil or config.PUSHDEER_API == "" then
            log.error("util_notify", "未配置 `config.PUSHDEER_API`")
            return
        end
        if config.PUSHDEER_KEY == nil or config.PUSHDEER_KEY == "" then
            log.error("util_notify", "未配置 `config.PUSHDEER_KEY`")
            return
        end

        local header = { ["Content-Type"] = "application/x-www-form-urlencoded" }
        local body = { pushkey = config.PUSHDEER_KEY or "", type = "text", text = msg }

        log.info("util_notify", "POST", config.PUSHDEER_API)
        return util_http.fetch(nil, "POST", config.PUSHDEER_API, header, urlencodeTab(body))
    end,
    -- 发送到 bark
    ["bark"] = function(msg)
        if config.BARK_API == nil or config.BARK_API == "" then
            log.error("util_notify", "未配置 `config.BARK_API`")
            return
        end
        if config.BARK_KEY == nil or config.BARK_KEY == "" then
            log.error("util_notify", "未配置 `config.BARK_KEY`")
            return
        end

        local header = { ["Content-Type"] = "application/x-www-form-urlencoded" }
        local body = { body = msg }
        local url = config.BARK_API .. "/" .. config.BARK_KEY

        log.info("util_notify", "POST", url)
        return util_http.fetch(nil, "POST", url, header, urlencodeTab(body))
    end,
    -- 发送到 pushplus
    ["pushplus"] = function(msg, title)
        if config.PUSHPLUS_API == nil or config.PUSHPLUS_API == "" then
            log.error("util_notify", "未配置 `config.PUSHPLUS_API`")
            return
        end
        if config.PUSHPLUS_KEY == nil or config.PUSHPLUS_KEY == "" then
            log.error("util_notify", "未配置 `config.PUSHPLUS_KEY`")
            return
        end

        -- 优先使用传入的动态 title，兜底为 "通知"
        local p_title = title or config.PUSHPLUS_TITLE
        if not p_title or p_title == "" then p_title = "通知" end

        -- 1. 将普通文本的换行符 \n 替换为 HTML 的换行标签 <br>，保证排版正常
        local html_msg = string.gsub(msg, "\n", "<br>")
        
        -- 2. 核心黑科技：在 HTML 尾部追加一段“不可见”的时间戳
        -- 这样每次请求的正文实质上都不一样，完美绕过 PushPlus 短期重复拦截机制！
        html_msg = html_msg .. "<div style='display:none;'>_time:" .. os.time() .. "</div>"

        local header = { ["Content-Type"] = "application/json" }
        -- 确保使用 html 模板才能使不可见标签生效
        local body = { content = html_msg, token = config.PUSHPLUS_KEY, template = "html", title = p_title }
        local url = config.PUSHPLUS_API
        local json_data = json.encode(body)

        log.info("util_notify", "POST pushplus", url, p_title)
        -- 将 nil 替换为 15000（即15秒强制超时）
        return util_http.fetch(15000, "POST", url, header, json_data)
    end,
    -- 发送到 dingtalk
    ["dingtalk"] = function(msg)
        if config.DINGTALK_WEBHOOK == nil or config.DINGTALK_WEBHOOK == "" then
            log.error("util_notify", "未配置 `config.DINGTALK_WEBHOOK`")
            return
        end

        local url = config.DINGTALK_WEBHOOK
        -- 如果配置了 config.DINGTALK_SECRET 则需要签名(加签), 没配置则为自定义关键词
        if (config.DINGTALK_SECRET and config.DINGTALK_SECRET ~= "") then
            -- 时间异常则等待同步
            if os.time() < 1714500000 then
                ntp.timeSync()
                sys.waitUntil("NTP_SUCCEED", 1000 * 10)
            end
            local timestamp = tostring(os.time()) .. "000"
            local origin_str = timestamp .. "\n" .. config.DINGTALK_SECRET
            local sign = crypto.hmac_sha256(origin_str, config.DINGTALK_SECRET):fromHex()
            sign = crypto.base64_encode(sign, #sign):urlEncode()
            url = url .. "&timestamp=" .. timestamp .. "&sign=" .. sign
        end

        local header = { ["Content-Type"] = "application/json; charset=utf-8" }
        local body = { msgtype = "text", text = { content = msg } }

        log.info("util_notify", "POST", url)
        local res_code, res_headers, res_body = util_http.fetch(nil, "POST", url, header, json.encode(body))

        -- 处理响应
        -- https://open.dingtalk.com/document/orgapp/custom-robots-send-group-messages
        if res_code == 200 and res_body and res_body ~= "" then
            local res_data = json.decode(res_body)
            local res_errcode = res_data.errcode or 0
            local res_errmsg = res_data.errmsg or ""
            -- 系统繁忙 / 发送速度太快而限流
            if res_errcode == -1 or res_errcode == 410100 then
                return 500, res_headers, res_body
            end
            -- timestamp 无效
            if res_errcode == 310000 and (string.find(res_errmsg, "timestamp") or string.find(res_errmsg, "过期")) then
                ntp.timeSync()
                return 500, res_headers, res_body
            end
        end
        return res_code, res_headers, res_body
    end,
    -- 发送到 feishu
    ["feishu"] = function(msg)
        if config.FEISHU_WEBHOOK == nil or config.FEISHU_WEBHOOK == "" then
            log.error("util_notify", "未配置 `config.FEISHU_WEBHOOK`")
            return
        end

        local header = { ["Content-Type"] = "application/json; charset=utf-8" }
        local body = { msg_type = "text", content = { text = msg } }
        local json_data = json.encode(body)

        log.info("util_notify", "POST", config.FEISHU_WEBHOOK)
        return util_http.fetch(nil, "POST", config.FEISHU_WEBHOOK, header, json_data)
    end,
    -- 发送到 wecom
    ["wecom"] = function(msg)
        if config.WECOM_WEBHOOK == nil or config.WECOM_WEBHOOK == "" then
            log.error("util_notify", "未配置 `config.WECOM_WEBHOOK`")
            return
        end

        local header = { ["Content-Type"] = "application/json; charset=utf-8" }
        local body = { msgtype = "text", text = { content = msg } }
        local json_data = json.encode(body)

        log.info("util_notify", "POST", config.WECOM_WEBHOOK)
        return util_http.fetch(nil, "POST", config.WECOM_WEBHOOK, header, json_data)
    end,
    -- 发送到 pushover
    ["pushover"] = function(msg)
        if config.PUSHOVER_API_TOKEN == nil or config.PUSHOVER_API_TOKEN == "" then
            log.error("util_notify", "未配置 `config.PUSHOVER_API_TOKEN`")
            return
        end
        if config.PUSHOVER_USER_KEY == nil or config.PUSHOVER_USER_KEY == "" then
            log.error("util_notify", "未配置 `config.PUSHOVER_USER_KEY`")
            return
        end

        local header = { ["Content-Type"] = "application/json; charset=utf-8" }
        local body = { token = config.PUSHOVER_API_TOKEN, user = config.PUSHOVER_USER_KEY, message = msg }

        local json_data = json.encode(body)

        local url = "https://api.pushover.net/1/messages.json"

        log.info("util_notify", "POST", url)
        return util_http.fetch(nil, "POST", url, header, json_data)
    end,
    -- 发送到 inotify
    ["inotify"] = function(msg)
        if config.INOTIFY_API == nil or config.INOTIFY_API == "" then
            log.error("util_notify", "未配置 `config.INOTIFY_API`")
            return
        end
        -- LuatOS-Air 不支持 endsWith, 所以注释掉
        -- if not config.INOTIFY_API:endsWith(".send") then
        --     log.error("util_notify", "`config.INOTIFY_API` 必须以 `.send` 结尾")
        --     return
        -- end

        local url = config.INOTIFY_API .. "/" .. string.urlEncode(msg)

        log.info("util_notify", "GET", url)
        return util_http.fetch(nil, "GET", url)
    end,
    -- 发送到 next-smtp-proxy
    ["next-smtp-proxy"] = function(msg)
        if config.NEXT_SMTP_PROXY_API == nil or config.NEXT_SMTP_PROXY_API == "" then
            log.error("util_notify", "未配置 `config.NEXT_SMTP_PROXY_API`")
            return
        end
        if config.NEXT_SMTP_PROXY_USER == nil or config.NEXT_SMTP_PROXY_USER == "" then
            log.error("util_notify", "未配置 `config.NEXT_SMTP_PROXY_USER`")
            return
        end
        if config.NEXT_SMTP_PROXY_PASSWORD == nil or config.NEXT_SMTP_PROXY_PASSWORD == "" then
            log.error("util_notify", "未配置 `config.NEXT_SMTP_PROXY_PASSWORD`")
            return
        end
        if config.NEXT_SMTP_PROXY_HOST == nil or config.NEXT_SMTP_PROXY_HOST == "" then
            log.error("util_notify", "未配置 `config.NEXT_SMTP_PROXY_HOST`")
            return
        end
        if config.NEXT_SMTP_PROXY_PORT == nil or config.NEXT_SMTP_PROXY_PORT == "" then
            log.error("util_notify", "未配置 `config.NEXT_SMTP_PROXY_PORT`")
            return
        end
        if config.NEXT_SMTP_PROXY_TO_EMAIL == nil or config.NEXT_SMTP_PROXY_TO_EMAIL == "" then
            log.error("util_notify", "未配置 `config.NEXT_SMTP_PROXY_TO_EMAIL`")
            return
        end

        local header = { ["Content-Type"] = "application/x-www-form-urlencoded" }
        local body = {
            user = config.NEXT_SMTP_PROXY_USER,
            password = config.NEXT_SMTP_PROXY_PASSWORD,
            host = config.NEXT_SMTP_PROXY_HOST,
            port = config.NEXT_SMTP_PROXY_PORT,
            form_name = config.NEXT_SMTP_PROXY_FORM_NAME,
            to_email = config.NEXT_SMTP_PROXY_TO_EMAIL,
            subject = config.NEXT_SMTP_PROXY_SUBJECT,
            text = msg,
        }

        log.info("util_notify", "POST", config.NEXT_SMTP_PROXY_API)
        return util_http.fetch(nil, "POST", config.NEXT_SMTP_PROXY_API, header, urlencodeTab(body))
    end,
    -- 发送到 serverchan
    ["serverchan"] = function(msg)
        if config.SERVERCHAN_API == nil or config.SERVERCHAN_API == "" then
            log.error("util_notify", "未配置 `config.SERVERCHAN_API`")
            return
        end

        if config.SERVERCHAN_TITLE == nil or config.SERVERCHAN_TITLE == "" then
            log.error("util_notify", "未配置 `config.SERVERCHAN_TITLE`")
            return
        end

        local header = { ["Content-Type"] = "application/x-www-form-urlencoded" }
        local body = { title = config.SERVERCHAN_TITLE, desp = msg }

        log.info("util_notify", "POST", config.SERVERCHAN_API)
        return util_http.fetch(nil, "POST", config.SERVERCHAN_API, header, urlencodeTab(body))
    end,
}

--- 构建设备信息字符串, 用于追加到通知消息中
-- @return (string) 设备信息
local function buildDeviceInfo()
    local msg = "\n"

    -- 本机号码
    local number = util_mobile.getNumber()
    if #number >= 18 then
        msg = msg .. "\nICCID: " .. number
    else
        msg = msg .. "\n本机号码: " .. number
    end

    -- IMEI
    -- local imei = misc.getImei()
    -- if imei ~= "" then
    --     msg = msg .. "\nIMEI: " .. imei
    -- end

    -- 开机时长
    -- rtos.tick() 系统启动后的计数个数 单位为5ms 0-5d638865→-5d638865-0
    local ms = rtos.tick() * 5
    local seconds = math.floor(ms / 1000)
    local minutes = math.floor(seconds / 60)
    local hours = math.floor(minutes / 60)
    seconds = seconds % 60
    minutes = minutes % 60
    local boot_time = string.format("%02d:%02d:%02d", hours, minutes, seconds)
    if ms >= 0 then
        msg = msg .. "\n开机时长: " .. boot_time
    end

    -- 运营商
    local oper = util_mobile.getOper(true)
    if oper ~= "" then
        msg = msg .. "\n运营商: " .. oper
    end

    -- 信号
    local rsrp = net.getRsrp() - 140
    if rsrp ~= 0 then
        msg = msg .. "\n信号: " .. rsrp .. "dBm"
    end

    -- 频段
    local band = net.getBand()
    if band ~= "" then
        msg = msg .. "\n频段: B" .. band
    end

    -- 温度
    local temperature = util_temperature.get()
    if temperature ~= "-99" then
        msg = msg .. "\n温度: " .. temperature .. "℃"
    end

    -- 型号
    -- local model_type = misc.getModelType()
    -- if model_type ~= "" then
    --     msg = msg .. "\n型号: " .. model_type
    -- end

    -- 系统版本
    -- local os_version = misc.getVersion()
    -- if os_version ~= "" then
    --     msg = msg .. "\n版本: " .. os_version
    -- end

    -- 电压
    local vbat = misc.getVbatt()
    vbat = string.format("%.3f", vbat / 1000)
    msg = msg .. "\n电压: " .. vbat .. "V"

    return msg
end

--- 发送通知
-- @param msg (string) 通知内容
-- @param channel (string) 通知渠道
-- @return (boolean) 是否发送成功/不需要重发
function send(msg, channel, title)
    log.info("util_notify.send", "发送通知", channel)

    -- 判断消息内容 msg
    if type(msg) ~= "string" then
        log.error("util_notify.send", "发送通知失败", "参数类型错误", type(msg))
        return true
    end
    if msg == "" then
        log.error("util_notify.send", "发送通知失败", "消息为空")
        return true
    end

    -- 判断通知渠道 channel
    if channel and notify[channel] == nil then
        log.error("util_notify.send", "发送通知失败", "未知通知渠道", channel)
        return true
    end

    -- 通知内容追加设备信息
    if config.NOTIFY_APPEND_MORE_INFO then
        msg = msg .. buildDeviceInfo()
    end

    -- 发送通知
    local code, headers, body = notify[channel](msg, title)
    -- 核心修复：code为nil代表网络超时或断网，必须返回false以触发重发机制！
    if code == nil then
        log.error("util_notify.send", "网络请求超时或无响应, 准备重发", "channel:", channel)
        return false
    end
    if code == -99 then
        log.info("util_notify.send", "发送通知失败, 无需重发", "code:", code, "body:", body)
        return true
    end
    if code >= 200 and code < 500 and code ~= 408 and code ~= 409 and code ~= 425 and code ~= 429 then
        log.info("util_notify.send", "发送通知成功", "code:", code, "body:", body)
        return true
    end
    log.error("util_notify.send", "发送通知失败, 等待重发", "code:", code, "body:", body)
    return false
end

--- 添加到消息队列
-- @param msg 消息内容
-- @param channels 通知渠道
function add(msg, channels)
    channels = channels or config.NOTIFY_TYPE
    if type(channels) ~= "table" then
        channels = { channels }
    end

    local is_fmt_obj = (type(msg) == "table" and msg._is_fmt_obj)
    local plain_msg = ""
    local msg_title = "通知" -- 默认预留标题

    if not is_fmt_obj then
        if type(msg) == "table" then
            plain_msg = table.concat(msg, "\n")
        else
            plain_msg = msg
        end
        
        -- 无感拦截并强制转换固定格式，同时精准提取 title
        if string.find(plain_msg, "#CALL") then
            msg_title = "来电通知"
            local caller = string.match(plain_msg, "号码:%s*(%d+)") or "未知号码"
            local action = string.match(plain_msg, "动作:%s*([^\n#]+)") or "无操作"
            action = string.gsub(action, "%s*$", "")
            plain_msg = caller .. "\n" .. action .. "\n" .. (util_mobile.getNumber() or "未知号码")
            
        elseif string.find(plain_msg, "#BOOT") or string.find(plain_msg, "启动") or string.find(plain_msg, "开机") then
            msg_title = "开机通知"
            local reason = string.match(plain_msg, "原因:%s*([^\n#]+)") or string.match(plain_msg, "([^\n]+重启[^%s]*)") or "常规开机"
            reason = string.gsub(reason, "%s*$", "")
            plain_msg = "BOOT_" .. reason .. "\n" .. (util_mobile.getNumber() or "未知号码")
            
        elseif string.find(plain_msg, "#CONTROL") then
            msg_title = "短信指令"
            -- 去除源文本中附带的 #CONTROL 标签（让推送到手机的内容更干净）
            plain_msg = string.gsub(plain_msg, "\n*#CONTROL%s*", "")
        end
    else
        -- 接收我们在 process_sms 里传来的 title (也就是发件号码)
        msg_title = msg.title or "短信通知"
    end

    for _, channel in ipairs(channels) do
        local final_msg = plain_msg
        local final_title = msg_title
        
        -- 如果是短信通知，则根据渠道要求提取相应文本
        if is_fmt_obj then
            local fmt_type = util_format.get_channel_format(channel)
            if fmt_type == 0 then final_msg = msg.fmt0
            elseif fmt_type == 2 then final_msg = msg.fmt2
            else final_msg = msg.fmt1 end
            

            -- ==== PushPlus 渠道专属标题拦截逻辑 ====
            if channel == "pushplus" then
                -- 如果是验证码短信，且成功提取出了纯数字验证码
                if msg.is_verify and msg.extracted and string.match(msg.extracted, "^%d+$") then
                    final_title = msg.extracted  -- 满足条件：纯验证码作为 title
                else
                     -- 【PushPlus 强制格式】：验证码/普通短信 + 设备号码
                     final_msg = final_msg .. "\n\n" .. (util_mobile.getNumber() or "未知号码")

                    -- 兜底为 "短信通知"
                    final_title = "短信通知"     -- 普通短信，或未开启提取、提取失败兜底
                end
            end
            -- =======================================
        end
        
        -- 将 title 连同 channel 和 msg 一起送入发送队列
        local item = { channel = channel, msg = final_msg, title = final_title, retry = 0 }
        if channel == "notifyme" then
            item.title = msg.title
        end
        table.insert(msg_queue, item)
    end
    
    sys.publish("NEW_MSG")
    log.info("util_notify.add", "添加到消息队列, 标题:", msg_title, "当前队列长度:", #msg_queue)
end

--- 轮询消息队列
--- 发送成功则从消息队列中删除
--- 发送失败则等待下次轮询
--- 轮询消息队列 (顺序防崩溃 + 异步无感重试版)
local function poll()
    local item, result
    while true do
        -- 消息队列非空, 且网络已注册
        if next(msg_queue) ~= nil and net.getState() == "REGISTERED" then
            log.info("util_notify.poll", "轮询消息队列中, 当前队列长度:", #msg_queue)

            item = msg_queue[1]
            table.remove(msg_queue, 1)

            if item.retry > (config.NOTIFY_RETRY_MAX or 100) then
                log.error("util_notify.poll", "超过最大重发次数, 丢弃", "msg:", item.msg)
            else
                -- 核心 1：保持顺序发送。避免底层 TLS 握手并发导致 CPU 卡死和 Socket 资源分配失败
                result = send(item.msg, item.channel, item.title)
                item.retry = item.retry + 1

                if result then
                    -- 发送成功提示音
                    util_audio.play(3, "FILE", "/lua/audio_http_success.mp3")
                else
                    -- 核心 2：失败异步重试。如果遇到 PushPlus 拥堵失败，绝不使用 sys.wait 阻塞主队列！
                    -- 而是开一个后台协程默默等 5 秒，再把它重新插回队列，让主队列立刻去发下一条。
                    log.info("util_notify.poll", "发送失败，放入后台倒计时重试:", item.channel)
                    sys.taskInit(function(failed_item)
                        sys.wait(5000) -- 后台静默等待 5 秒
                        table.insert(msg_queue, failed_item) -- 重新插回队尾
                        sys.publish("NEW_MSG") -- 唤醒队列
                    end, item)
                end
            end
            
            -- 核心 3：两次发送之间留出 500ms 缓冲，给系统释放上一个 HTTP 连接内存的时间
            sys.wait(50)
        else
            sys.waitUntil("NEW_MSG", 1000 * 10)
        end
    end
end
-- ================== 1. 动态模板工厂 ==================
local NOTIFY_WEBHOOKS = {
    pushplus = {
        url = "http://www.pushplus.plus/send",
        method = "POST",
        headers = { ["Content-Type"] = "application/json" },
        body = [[{"token":"%s","title":"{{title}}","content":"{{contentHtml}}","template":"html"}]]
    },
    notifyme = {
        url = "%s",
        method = "POST",
        headers = { ["Content-Type"] = "application/json" },
        body = [[{"data":{"uuid":"%s","ttl":86400,"priority":"high","data":{"title":"{{title}}","body":"{{contentText}}","group":"剪贴板","actionType":4,"bigText":true}}}]]
    },
    ntfy = {
        url = "%s",
        method = "POST",
        headers = { ["Title"] = "{{title}}", ["Content-Type"] = "text/plain; charset=utf-8" },
        body = "{{contentText}}"
    },
    gotify = {
        url = "%s/message?token=%s",
        method = "POST",
        headers = { ["Content-Type"] = "application/json" },
        body = [[{"title":"{{title}}","message":"{{contentText}}","priority":%d}]]
    }
}

-- 读取 config.lua 里的传统配置，动态生成 Webhook 模板池
-- 移除 local，利用 module(..., package.seeall) 自动导出
function get_dynamic_webhooks()
    local webhooks = {}
    local types = config.NOTIFY_TYPE or {}
    
    for _, t in ipairs(types) do
        if t == "pushplus" and config.PUSHPLUS_KEY and config.PUSHPLUS_KEY ~= "" then
            local tpl = NOTIFY_WEBHOOKS.pushplus
            table.insert(webhooks, {
                url = config.PUSHPLUS_API or tpl.url,
                method = tpl.method,
                headers = tpl.headers,
                body = string.format(tpl.body, config.PUSHPLUS_KEY)
            })
        elseif t == "notifyme" and config.NOTIFYME_LIST then
            local tpl = NOTIFY_WEBHOOKS.notifyme
            for _, item in ipairs(config.NOTIFYME_LIST) do
                table.insert(webhooks, {
                    url = string.format(tpl.url, item.api),
                    method = tpl.method,
                    headers = tpl.headers,
                    body = string.format(tpl.body, item.uuid)
                })
            end
        elseif t == "ntfy" and config.NTFY_LIST then
            local tpl = NOTIFY_WEBHOOKS.ntfy
            for _, url in ipairs(config.NTFY_LIST) do
                table.insert(webhooks, {
                    url = string.format(tpl.url, url),
                    method = tpl.method,
                    headers = tpl.headers,
                    body = tpl.body
                })
            end
        elseif t == "gotify" and config.GOTIFY_TOKEN then
            local tpl = NOTIFY_WEBHOOKS.gotify
            local prio = config.GOTIFY_PRIORITY or 8
            local base = config.GOTIFY_API or ""
            table.insert(webhooks, {
                url = string.format(tpl.url, base, config.GOTIFY_TOKEN),
                method = tpl.method,
                headers = tpl.headers,
                body = string.format(tpl.body, prio)
            })
        end
    end
    return webhooks
end

-- ================== 2. 兜底直推核心 ==================
-- 当服务端推送失败或超时，设备端接管该 URL 进行原生的 4G 直推
-- 移除 local 进行自动导出
function execute_fallback(url, title, contentText, contentHtml)
    log.warn("FALLBACK", "触发设备端兜底直推: " .. url)
    
    -- 致命错误防范：防止空传参导致底层的 string.gsub 直接崩溃重启
    title = title or "通知"
    contentText = contentText or ""
    contentHtml = contentHtml or ""
    
    local webhooks = get_dynamic_webhooks()
    
    for _, hook in ipairs(webhooks) do
        -- 匹配失败的 URL，构造对应原生 HTTP 请求
        if hook.url == url then
            local body_str = hook.body or ""
            -- 简单的模板替换 (Lua 原生支持)
            body_str = string.gsub(body_str, "{{title}}", (string.gsub(title, '"', '\\"')))
            body_str = string.gsub(body_str, "{{contentText}}", (string.gsub(contentText, '"', '\\"')))
            body_str = string.gsub(body_str, "{{contentHtml}}", (string.gsub(contentHtml, '"', '\\"')))
            
            -- 去除换行符以防 JSON 损坏
            body_str = string.gsub(body_str, "\n", "\\n")
            body_str = string.gsub(body_str, "\r", "")

            -- 发起真实底层 HTTP 请求 (由于 fallback 时不希望再被 ws 代理拦截，可以加个特殊 Header 或直接用底层的 http.request 原生方法)
            sys.taskInit(function()
                local http = require("http")
                -- 临时关闭拦截标志，发完再恢复，防止死循环
                local temp_ws_status = _G.ws_connected
                _G.ws_connected = false 
                http.request(hook.method, hook.url, nil, hook.headers, body_str, 15000, function(result, prompt, head, body)
                    log.info("FALLBACK", "兜底直推结果 -> code:" .. tostring(prompt))
                end)
                _G.ws_connected = temp_ws_status
            end)
            break
        end
    end
end

-- 直接保留原始定时器即可，无需 return 
sys.taskInit(poll)
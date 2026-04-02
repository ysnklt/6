local websocket = require "websocket"
local log = require "log"
local sys = require "sys"
local misc = require "misc"
local util_mobile = require "util_mobile"
local util_notify = require "util_notify"
local util_format = require "util_format"
local util_temperature = require "util_temperature"
local nvm = require "nvm"

-- 【核心修复1】：必须恢复原作者的全局 config 映射！
-- 因为底层的历史记录、通知推送等模块全部高度依赖全局 config，失去它会导致电话和短信进程直接崩溃。
_G.config = nvm.para

local function parse_config(config_text)
    if type(config_text) ~= "string" or config_text == "" then
        return nil, "配置文本不能为空"
    end
    local processed_text = config_text:gsub("module%(%.%.%.%)", ""):gsub("%-%-[^\n]*", ""):gsub("\n%s*\n", "\n")
    local env = {}
    local chunk = loadstring(processed_text)
    if chunk then
        setfenv(chunk, env)
        chunk()
    else
        log.info("set_config", "Failed to parse_config")
    end
    return env
end

local function handleTask(ws, json_data)
    log.info("websocket", json_data.task)

    if json_data.type == "task" and json_data.taskId then
        sys.taskInit(function()
            local result = nil
            local error = nil

            local success, err = pcall(function()
                if json_data.task == "get_temperature" then
                    result = util_temperature.get()
                elseif json_data.task == "at_cmd" then
                    if not json_data.command then
                        error = "缺少必要参数: command"
                    else
                        local response = ""
                        local taskId = json_data.taskId
                        local function atResponseHandler(cmd, req_success, resp, inter)
                            if inter then response = response .. inter .. "\n" end
                            if resp then response = response .. resp end
                            local response_data = {
                                type = "task_result",
                                taskId = taskId,
                                task = json_data.task,
                                result = response,
                                error = nil
                            }
                            ws:send(json.encode(response_data), true)
                        end
                        ril.request(json_data.command, nil, atResponseHandler)
                        return
                    end
                elseif json_data.task == "send_sms" then
                    if not json_data.rcv_phone or not json_data.content then
                        error = "缺少必要参数: rcv_phone 或 content"
                    else
                        local sms_success, sms_err = pcall(function()
                            sms.send(json_data.rcv_phone, json_data.content)
                        end)
                        if sms_success then
                            result = "短信发送成功"
                        else
                            error = "短信发送失败: " .. tostring(sms_err)
                        end
                    end
                -- ================= 处理拉取历史短信的请求 =================
                elseif json_data.task == "get_history_sms" then
                    local util_history_sms = require("util_history_sms")
                    local count = json_data.count and tonumber(json_data.count) or 50
                    result = {
                        success = true,
                        data = util_history_sms.get_history_raw(count)
                    }
                -- ================= 新增：处理前端传来的批量删除短信指令 =================
                elseif json_data.task == "delete_history_sms" then
                    local util_history_sms = require("util_history_sms")
                    if json_data.msg_ids then
                        util_history_sms.delete_history(json_data.msg_ids)
                    end
                    result = { success = true }
                -- ======================================================================

                -- ================= [新增] 处理拉取历史来电的请求 =================
                elseif json_data.task == "get_history_call" then
                    local util_history_call = require("util_history_call")
                    local count = json_data.count and tonumber(json_data.count) or 50
                    result = {
                        success = true,
                        data = util_history_call.get_history_raw(count)
                    }
                -- ================= [新增] 处理前端传来的批量删除来电指令 =================
                elseif json_data.task == "delete_history_call" then
                    local util_history_call = require("util_history_call")
                    if json_data.record_ids then
                        util_history_call.delete_history(json_data.record_ids)
                    end
                    result = { success = true }
                -- ======================================================================
                -- ================= [新增] 处理前端动态特权窗口指令 =================
                elseif json_data.task == "OPEN_WINDOW" then
                    _G.dynamicWindowActive = true
                    -- 120秒后自动关闭
                    sys.timerStart(function() _G.dynamicWindowActive = false end, 120000)
                    result = "特权窗口已开启(120s)"
                -- ======================================================================

                elseif json_data.task == "get_config" then
                    local file = io.open("/nvm_para.lua", "r")
                    if file then
                        local content = file:read("*a")
                        file:close()
                        result = content
                    else
                        error = "无法读取/nvm_para.lua文件"
                    end
                elseif json_data.task == "set_config" then
                    if not json_data.configText or type(json_data.configText) ~= "string" then
                        error = "缺少必要参数: configText (必须是字符串)"
                    else
                        local config_table, cfg_err = parse_config(json_data.configText)
                        if not config_table then
                            log.info('set_config', cfg_err)
                        else
                            for k, v in pairs(config_table) do
                                if type(v) == 'number' or type(v) == 'string' or type(v) == "boolean" or type(v) == "table" then
                                    nvm.set(k, v)
                                end
                            end
                            config = nvm.para
                            local file = io.open("/nvm_para.lua", "w+")
                            if file then
                                file:write(json_data.configText)
                                file:close()
                                sync_config_to_server()
                                log.info("websocket", "热更新配置已推送到服务端")
                            else
                                error = "无法写入/nvm_para.lua文件"
                            end
                            result = { success = true }
                        end
                    end
                else
                    error = "未知的任务类型: " .. (json_data.task or "nil")
                end
            end)

            if not success then error = err end

            local response = { type = "task_result", taskId = json_data.taskId, task = json_data.task, result = result, error = error }
            if not error then log.info('websocket', error) end
            ws:send(json.encode(response), true)
        end)
    end
end

-- 定义在外部的安全 WS 实例，用于给底层发送消息解耦
local ws_instance 

-- ================= 监听系统中其他模块的发送请求（解耦处理内存更安全） =================
sys.subscribe("WEBSOCKET_SEND", function(data)
    if ws_instance then
        -- 【解决问题 6】：强制带上 true 参数，确保发送的是 Text(文本帧) 而不是 Binary(二进制帧)
        pcall(function() ws_instance:send(data, true) end)
    end
end)
-- =================================================================================

-- 提取为一个复用函数，用于连接和热更新时同步配置
local function sync_config_to_server()
    local util_notify = require("util_notify")
    local payload = {
        type = "online",
        imei = misc.getImei(),
        phone = util_mobile.getNumber(),
        config = {
            PROCESS_VERIFY_CODE = config.PROCESS_VERIFY_CODE,
            FORWARD_NORMAL_SMS = config.FORWARD_NORMAL_SMS,
            FORMAT2_CHANNELS = config.FORMAT2_CHANNELS or {},
            FORMAT_OVERRIDE_TIMEOUT = config.FORMAT_OVERRIDE_TIMEOUT or 10,
            SMS_KEYWORD_LIST = config.SMS_KEYWORD_LIST or {},
            HISTORY_SMS_MAX = config.HISTORY_SMS_MAX or 1000,
            HISTORY_RECORD_MAX = config.HISTORY_RECORD_MAX or 1000,
            HISTORY_CALL_MAX = config.HISTORY_CALL_MAX or 1000,
            cloudSpamCheck = config.cloudSpamCheck,
            spamKeywords = config.spamKeywords or {},
            BAIDU_ASR_API_KEY = config.BAIDU_ASR_API_KEY,
            BAIDU_ASR_SECRET_KEY = config.BAIDU_ASR_SECRET_KEY,
            SMS_REPLY_BYPASS_TIMEOUT = config.SMS_REPLY_BYPASS_TIMEOUT or 1,
            SMS_REPLY_BYPASS_COUNT = config.SMS_REPLY_BYPASS_COUNT or 1,
            UPLOAD_URL = config.UPLOAD_URL,
            WEBSOCKET_URL = config.WEBSOCKET_URL,
            webhooks = util_notify.get_dynamic_webhooks() -- 自动挂载刚刚写的动态模板
        }
    }
    ws_instance:send(json.encode(payload), true)
end

local function startWebSocket()
    log.info("websocket", "开始连接")
    -- 恢复直接使用 config.WEBSOCKET_URL
    ws_instance = websocket.new(config.WEBSOCKET_URL)

    ws_instance:on("open", function()
        log.info("websocket", "连接已打开")
        _G.ws_connected = true  
        sync_config_to_server()
    end)

    ws_instance:on("message", function(data)
        local success, json_data = pcall(json.decode, data)
        if success then
            -- 【核心修复2】：拦截服务器发来的判定结果，并广播给 handler_call！
            -- （之前漏了这段，导致设备收到放行指令却不执行）
            if json_data.type == "WS_CMD_CALL_ACTION" then
                sys.publish("WS_CMD_CALL_ACTION", json_data)
            elseif json_data.type == "push_ack" then
                -- 接收 msg_id，用于精确取消对应的 3 秒兜底
                if json_data.success and json_data.msg_id then
                    sys.publish("WS_PUSH_SUCCESS", json_data.msg_id)
                end
            else
                handleTask(ws_instance, json_data)
            end
        end
    end)

    ws_instance:on("close", function() 
        log.info("websocket", "连接关闭") 
        _G.ws_connected = false -- 【新增】切断代理，设备后续通知走 4G 直连
    end)
    
    ws_instance:on("error", function(ws, err) 
        log.error("websocket", "连接错误", err) 
        _G.ws_connected = false -- 【新增】遇到错误立即降级，保底发送
    end)

    ws_instance:start(120)
end
-- ==============================================

local pending_events = {}
sys.subscribe("WS_PUSH_SUCCESS", function(msg_id)
    if pending_events[msg_id] then
        if pending_events[msg_id].timer_id then
            sys.timerStop(pending_events[msg_id].timer_id)
        end
        -- 采用状态标记，防止协程竞争导致空指针
        pending_events[msg_id].acked = true
        log.info("WS", "收到服务端确认，已取消本地 3 秒设备直推, ID: " .. tostring(msg_id))
    end
end)

-- 更新底部的 send_raw_event
function send_raw_event(event_name, event_data)
    -- 此函数是所有事件通知的统一入口。
    -- 它确保消息总是先进入本地队列，然后尝试通过服务器推送。
    -- util_notify.lua 中的 poll() 函数会根据服务器的ACK回执来决定是丢弃本地消息（防止重复）还是执行本地推送（兜底）。

    local msg_id = tostring(rtos.tick()) .. tostring(math.random(1000, 9999))
    _G.ws_pending_event_id = msg_id

    -- ==== 极致优化 3：第一时间上报 event，把沉重的正则与组装运算扔进后台 ====
    if _G.ws_connected then
        log.info("WS", "服务端已连接，极速上报原始事件: " .. event_name .. ", ID: " .. msg_id)
        local payload = { type = "event", msg_id = msg_id, imei = misc.getImei(), event = event_name, data = event_data }
        ws_instance:send(json.encode(payload), true)
        
        -- 先占位，防止 Node.js 光速秒回 ACK 时导致下标找不到
        pending_events[msg_id] = { acked = false }
    end

    -- 开启异步后台协程，慢慢准备本地兜底可能会用到的复杂消息体
    sys.taskInit(function()
    -- 步骤 1: 根据事件类型，准备用于本地推送的消息体。
    local msg_for_local_queue
    if event_name == "call" then
        -- 为本地通知队列重建旧的 #CALL 格式消息
        msg_for_local_queue = "号码:" .. (event_data.phone or "未知") .. "\n动作:" .. (event_data.action or "未知") .. "\n#CALL"
    elseif event_name == "sms" then
        -- 对于短信，调用格式化工具来获取标准对象
        local date = os.date("*t")
        local datetime = string.format("%d-%02d-%02d %02d:%02d:%02d", date.year, date.month, date.day, date.hour, date.min, date.sec)
        -- 此处的 process_sms 包含极其耗时的正则提取逻辑，不再阻塞主线程
        local should_forward, fmt_obj = util_format.process_sms(event_data.phone, event_data.text, datetime)
        
        if not should_forward then
            log.info("WS", "短信不满足转发条件，已拦截，不触发任何通知")
            pending_events[msg_id] = nil
            return -- 终止此事件的所有处理
        end
        msg_for_local_queue = fmt_obj
    elseif event_name == "boot" then
        -- 重建开机消息
        msg_for_local_queue = "#BOOT_" .. (rtos.poweron_reason())
    end

    -- 如果没有可通知的消息（例如，被过滤的短信），则退出
    if not msg_for_local_queue then return end

    if _G.ws_connected then
        -- 如果在这几百毫秒的后台计算期间，Node.js 已经光速回复了 ACK，则直接清理垃圾，不用等3秒
        if pending_events[msg_id] and pending_events[msg_id].acked then
            log.info("WS", "Node 服务端已光速确认，跳过本地 3 秒兜底等待, ID: " .. tostring(msg_id))
            pending_events[msg_id] = nil
            return
        end

        -- 启动 3 秒超时定时器，如果 3 秒内没收到成功 ACK，触发设备端直推
        local timer_id = sys.timerStart(function()
            log.warn("WS", "服务端 3 秒内未确认，触发本地设备直推, ID: " .. msg_id)
            util_notify.add(msg_for_local_queue)
            pending_events[msg_id] = nil
        end, 3000)
        if pending_events[msg_id] then
            pending_events[msg_id].timer_id = timer_id
        end
    else
        -- 步骤 4: 没有网络连接，立刻走本地原生推送
        log.warn("WS", "服务端未连接，将由设备端兜底推送, ID: " .. msg_id)
        util_notify.add(msg_for_local_queue)
    end
    end)
end
return { 
    start = startWebSocket,
    send_raw_event = send_raw_event 
}
--- util_history_sms.lua
-- 独立的历史短信功能模块，用于存储、分类短信并提供外部访问接口
module(..., package.seeall)

-- 在内存中缓存历史短信的表
local history_list = {}

-- ==== 极致速度优化：将频繁调用的内置函数缓存为局部变量 ====
local s_match = string.match
local s_find  = string.find
local s_sub   = string.sub
local t_insert = table.insert
local t_remove = table.remove
local m_min   = math.min
local m_max   = math.max

-- 引入系统依赖
local misc = require "misc"
local sys = require "sys"
local util_mobile = require "util_mobile"

--- 外部删除接口：根据 msg_id 列表删除设备端对应的短信
function delete_history(msg_ids)
    if type(msg_ids) ~= "table" then return end
    local to_delete = {}
    for _, id in ipairs(msg_ids) do
        to_delete[id] = true
    end

    -- 倒序遍历安全删除
    for i = #history_list, 1, -1 do
        if to_delete[history_list[i].msg_id] then
            t_remove(history_list, i)
        end
    end
end

--- 添加一条历史短信记录（极限优化：采用异步任务处理）
function add(sender_number, sms_content, datetime)
    sys.taskInit(function()
        sms_content = type(sms_content) == "string" and sms_content or ""
        if s_match(sms_content, "^[Hh][Ii][Ss][Tt][Oo][Rr][Yy],%d+$") then return end

        sender_number = type(sender_number) == "string" and sender_number or "未知"
        datetime = type(datetime) == "string" and datetime or ""
        
        -- 获取当前插入的本机号码，并生成该条短信的唯一 ID
        local current_phone = util_mobile.getNumber() or "未知本机号码"
        local msg_id = tostring(os.time()) .. "_" .. tostring(math.random(1000, 9999))

        local short_time = s_match(datetime, "(%d%d:%d%d)") or datetime
        local category = "normal"
        local display_content = sms_content

        -- 提取验证码逻辑
        if config.PROCESS_VERIFY_CODE ~= false then
            local keywords = config.SMS_KEYWORD_LIST or { "验证码", "取件码", "随机码", "密码" }
            local k_pos = {}
            for _, kw in ipairs(keywords) do
                local s, e = 1, 1
                while true do
                    s, e = s_find(sms_content, kw, e)
                    if not s then break end
                    t_insert(k_pos, {s=s, e=e})
                    e = e + 1
                end
            end

            if #k_pos > 0 then
                category = "verify_code"
                local candidates = {}
                local search_start = 1
                while true do
                    local s, e = s_find(sms_content, "%d+", search_start)
                    if not s then break end
                    local digit_str = s_sub(sms_content, s, e)
                    local len = #digit_str
                    if len >= 4 and len <= 6 then
                        local min_dist = 9999
                        for _, kp in ipairs(k_pos) do
                            local dist = m_max(0, m_max(kp.s - e, s - kp.e))
                            if dist < min_dist then min_dist = dist end
                        end
                        if min_dist <= 20 then
                            t_insert(candidates, {str=digit_str, dist=min_dist, len=len})
                        end
                    end
                    search_start = e + 1
                end

                if #candidates > 0 then
                    table.sort(candidates, function(a, b)
                        if a.dist == b.dist then return a.len > b.len end
                        return a.dist < b.dist
                    end)
                    display_content = candidates[1].str
                end
            end
        end

        local sms_obj = {
            msg_id = msg_id,
            receiver = current_phone, -- 绑定当前手机号
            full_time = datetime,
            short_time = short_time,
            sender = sender_number,
            full_content = sms_content,
            display_content = display_content,
            category = category
        }

        t_insert(history_list, 1, sms_obj)

        -- 智能限制最大存储数量：优先删除不是本机的旧短信，全满再按时间删除旧短信
        local max_count = config.HISTORY_SMS_MAX or 1000
        while #history_list > max_count do
            local removed = false
            for i = #history_list, 1, -1 do
                if history_list[i].receiver ~= current_phone then
                    t_remove(history_list, i)
                    removed = true
                    break
                end
            end
            if not removed then t_remove(history_list, #history_list) end
        end

        -- 推送至服务器
        if config.WEBSOCKET_URL then
            local payload = {
                type = "sms_report",
                msg_id = msg_id,
                imei = misc.getImei(),
                receiver = current_phone,
                sender = sender_number,
                content = sms_content,
                time = datetime
            }
            sys.publish("WEBSOCKET_SEND", _G.json.encode(payload))
        end
    end)
end 

--- 获取给短信指令的数据 (仅返回当前号码的)
function get_history_text(count)
    if not count or count <= 0 then return "" end
    local current_phone = util_mobile.getNumber() or ""
    local result = {}
    local matched_count = 0
    for i = 1, #history_list do
        local item = history_list[i]
        if item.receiver == current_phone then
            matched_count = matched_count + 1
            t_insert(result, string.format("%d、%s %s %s", matched_count, item.short_time, item.sender, item.display_content))
            if matched_count >= count then break end
        end
    end
    return table.concat(result, "\n")
end

--- 获取给 WebSocket 的数据 (仅返回当前号码的)
function get_history_raw(count)
    local current_phone = util_mobile.getNumber() or ""
    local result = {}
    for i = 1, #history_list do
        if history_list[i].receiver == current_phone then
            t_insert(result, history_list[i])
            if count and #result >= count then break end
        end
    end
    return result
end
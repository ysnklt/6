--- util_history_call.lua
-- 独立的历史来电功能模块，用于在内存中存储并提供外部访问接口
module(..., package.seeall)

-- 在内存中缓存历史记录的表 (和历史短信一样，不再读写本地文件防阻塞)
local history_list = {}
local t_insert = table.insert
local t_remove = table.remove

-- 引入系统依赖
local misc = require "misc"
local sys = require "sys"
local util_mobile = require "util_mobile"

--- 外部删除接口：根据 record_id 列表删除设备端对应的来电记录
function delete_history(record_ids)
    if type(record_ids) ~= "table" then return end
    local to_delete = {}
    for _, id in ipairs(record_ids) do
        to_delete[id] = true
    end

    -- 倒序遍历安全删除
    for i = #history_list, 1, -1 do
        if to_delete[history_list[i].record_id] then
            t_remove(history_list, i)
        end
    end
end

--- 添加一条历史来电记录（极限优化：采用异步任务处理）
function add(caller_number, action_str)
    sys.taskInit(function()
        caller_number = type(caller_number) == "string" and caller_number or "未知号码"
        action_str = type(action_str) == "string" and action_str or "未知动作"
        
        -- 获取当前插入的本机号码
        local current_phone = util_mobile.getNumber() or "未知本机号码"
        
        -- 生成时间戳和前端匹配的时间格式
        local time_val = os.time()
        local date = os.date("*t", time_val)
        local time_str = string.format("%02d/%02d/%02d,%02d:%02d:%02d", date.year%100, date.month, date.day, date.hour, date.min, date.sec)
        
        -- 生成唯一ID
        local record_id = tostring(time_val) .. "_" .. tostring(math.random(1000, 9999))

        local call_obj = {
            record_id = record_id,
            receiver = current_phone, -- 绑定当前手机号
            caller = caller_number,
            action = action_str,
            time = time_str
        }

        t_insert(history_list, 1, call_obj)

        -- 智能限制最大存储数量：优先删除不是本机的旧记录
        local max_count = config.HISTORY_CALL_MAX or 500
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

        -- 推送至服务器 (使用 _G.json，不再引发 require 报错)
        if config.WEBSOCKET_URL then
            local payload = {
                type = "call_report",
                record_id = record_id,
                imei = misc.getImei(),
                receiver = current_phone,
                caller = caller_number,
                action = action_str,
                time = time_str
            }
            sys.publish("WEBSOCKET_SEND", _G.json.encode(payload))
        end
    end)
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
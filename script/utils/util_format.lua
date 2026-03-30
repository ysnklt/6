module(..., package.seeall)

require "util_mobile"

-- 全局格式覆盖状态
local format_override = nil
local override_expire_time = 0

-- 全局临时放行状态（用于短信指令发信后接收回复）
local bypass_reply = { number = nil, expire_time = 0, count = 0 }

--- 外部访问接口：设置指定号码的临时放行规则
function set_reply_bypass(target_number)
    if not target_number then return end
    bypass_reply.number = target_number
    local timeout = (config.SMS_REPLY_BYPASS_TIMEOUT or 1) * 60
    bypass_reply.expire_time = os.time() + timeout
    bypass_reply.count = config.SMS_REPLY_BYPASS_COUNT or 1
    log.info("util_format", "已设置临时放行回复", target_number, bypass_reply.count .. "次", timeout .. "秒内有效")
end

--- 预留：处理长文本（可应对超长短信截断或分片）
local function process_long_text(text)
    if not text then return "" end
    -- 假设超过1000字符进行截断兜底处理
    if #text > 1000 then
        return string.sub(text, 1, 1000) .. "\n[长文本已截断]"
    end
    return text
end

--- 外部访问接口 (处理 format,X 指令)
function process_external_command(cmd_str)
    if type(cmd_str) ~= "string" then return false end
    local fmt = string.match(string.upper(cmd_str), "^FORMAT,(%d)$")
    if fmt then
        fmt = tonumber(fmt)
        format_override = fmt
        -- 设置自定义超时时间（分钟转秒）
        local timeout = (config.FORMAT_OVERRIDE_TIMEOUT or 10) * 60
        override_expire_time = os.time() + timeout
        return true, "短信通知格式已切换为: 格式" .. fmt
    end
    return false
end

--- 获取某渠道当前应使用的格式 (0, 1, 2)
function get_channel_format(channel)
    local is_fmt2_channel = false
    if config.FORMAT2_CHANNELS then
        for _, c in ipairs(config.FORMAT2_CHANNELS) do
            if c == channel then is_fmt2_channel = true; break end
        end
    end

    if format_override then
        if is_fmt2_channel then
            -- 配置内的渠道：判断是否超时
            if os.time() <= override_expire_time then
                return format_override
            else
                return 2 -- 超时恢复配置渠道默认的格式2
            end
        else
            -- 非配置渠道：永久覆盖
            return format_override
        end
    end

    return is_fmt2_channel and 2 or 1 -- 默认：配置渠道为2，非配置渠道为1
end

--- 提取验证码核心逻辑（Lua 原生距离计算）
local function extract_code(content)
    content = process_long_text(content)
    local keywords = config.SMS_KEYWORD_LIST or { "验证码", "取件码", "随机码", "密码" }
    local k_pos = {}
    
    -- 1. 找到所有关键词位置
    for _, kw in ipairs(keywords) do
        local s, e = 1, 1
        while true do
            s, e = string.find(content, kw, e)
            if not s then break end
            table.insert(k_pos, {s=s, e=e})
            e = e + 1
        end
    end

    local is_verify_sms = (#k_pos > 0)
    if not is_verify_sms then
        return false, content -- 非验证码短信
    end

    -- 如果关闭了处理验证码开关，则不提取，原样返回
    if config.PROCESS_VERIFY_CODE == false then
        return true, content 
    end

    -- 2. 查找所有的连续数字 (4~6位)
    local candidates = {}
    local search_start = 1
    while true do
        local s, e = string.find(content, "%d+", search_start)
        if not s then break end
        local digit_str = string.sub(content, s, e)
        local len = #digit_str
        if len >= 4 and len <= 6 then
            -- 3. 计算与最近关键词的距离
            local min_dist = 9999
            for _, kp in ipairs(k_pos) do
                local dist = math.max(0, math.max(kp.s - e, s - kp.e))
                if dist < min_dist then min_dist = dist end
            end
            -- 距离<=20才算有效
            if min_dist <= 20 then
                table.insert(candidates, {str=digit_str, dist=min_dist, len=len})
            end
        end
        search_start = e + 1
    end

    -- 4. 兜底判定
    if #candidates == 0 then
        return true, "未提取到验证码\n" .. content
    end

    -- 排序：距离相同取更长位数，否则取距离最小
    table.sort(candidates, function(a, b)
        if a.dist == b.dist then return a.len > b.len end
        return a.dist < b.dist
    end)

    return true, candidates[1].str
end

--- 短信主处理出口
function process_sms(sender_number, sms_content, datetime)
    local is_verify, extracted_content = extract_code(sms_content)
    
    -- 判断是否需要转发
    local should_forward = true
    if not is_verify and config.FORWARD_NORMAL_SMS == false then
        should_forward = false
        
        -- ==== 新增：检查是否触发临时放行名单 ====
        if bypass_reply.number == sender_number and bypass_reply.count > 0 and os.time() <= bypass_reply.expire_time then
            should_forward = true
            bypass_reply.count = bypass_reply.count - 1 -- 扣减一次可用次数
            log.info("util_format", "触发临时放行规则", sender_number, "剩余次数:", bypass_reply.count)
        end
        -- =========================================
    end

    local my_num = util_mobile.getNumber() or "未知本机号码"

    -- 格式化构造
    local fmt0 = sms_content .. "\n\n发件号码: " .. sender_number .. "\n\n发件时间: " .. datetime .. "\n\n#SMS"
    local fmt1 = extracted_content .. "\n" .. my_num
    local fmt2 = extracted_content

    return should_forward, {
        _is_fmt_obj = true,
        title = sender_number,   -- <=== 新增这一行：将发件号码作为标题传出
        is_verify = is_verify,          -- <=== 新增：标记这是否是一条验证码短信
        extracted = extracted_content,  -- <=== 新增：提取出来的结果
        fmt0 = fmt0,
        fmt1 = fmt1,
        fmt2 = fmt2
    }
end
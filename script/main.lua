PROJECT = "air724ug-forwarder"
VERSION = "1.0.0"

require "log"
LOG_LEVEL = log.LOGLEVEL_INFO
require "config"
require "nvm"
nvm.init("config.lua")
require "audio"
audio.setStrategy(1)
require "cc"
require "common"
require "http"
require "misc"
require "net"
require "netLed"
require "ntp"
require "powerKey"
require "record"
require "ril"
require "sim"
require "sms"
require "sys"
require "util_mobile"
require "util_audio"
require "util_http"
require "util_notify"
require "util_temperature"
require "util_ntp"
require "handler_call"
require "handler_powerkey"
require "handler_sms"
require "usbmsc"

-- 输出音频通道选项, 0:听筒 1:耳机 2:喇叭
-- 输入音频通道选项, 0:main_mic 1:auxiliary_mic 3:headphone_mic_left 4:headphone_mic_right

-- 静音音频通道
AUDIO_OUTPUT_CHANNEL_MUTE = 0
AUDIO_INPUT_CHANNEL_MUTE = 1
-- 正常音频通道
AUDIO_OUTPUT_CHANNEL_NORMAL = 2
AUDIO_INPUT_CHANNEL_NORMAL = 0

audio.setChannel(AUDIO_OUTPUT_CHANNEL_NORMAL, AUDIO_INPUT_CHANNEL_NORMAL)

-- 配置内部 PA 类型 audiocore.CLASS_AB, audiocore.CLASS_D
audiocore.setpa(audiocore.CLASS_D)
-- 配置外部 PA
-- pins.setup(pio.P0_14, 0)
-- audiocore.pa(pio.P0_14, 1, 0, 0)
-- audio.setChannel(1)

-- 设置睡眠等待时间
-- ril.request("AT+WAKETIM=0")

-- 定时查询温度
sys.timerLoopStart(util_temperature.get, 1000 * 60)
-- 定时查询 信号强度 基站信息
net.startQueryAll(1000 * 60, 1000 * 60 * 10)

-- RNDIS
ril.request("AT+RNDISCALL=" .. (nvm.get("RNDIS_ENABLE") and 1 or 0) .. ",0")

-- NET 指示灯, LTE 指示灯
if nvm.get("LED_ENABLE") then
    pmd.ldoset(2, pmd.LDO_VLCD)
end
netLed.setup(true, pio.P0_1, pio.P0_4)
netLed.updateBlinkTime("SCK", 50, 50)
netLed.updateBlinkTime("GPRS", 200, 2000)

-- 开机查询本机号码
sim.setQueryNumber(true)
sys.timerStart(ril.request, 3000, "AT+CNUM")
-- 如果查询不到本机号码, 可以取消下面注释的代码, 尝试手动写入到 SIM 卡, 写入成功后注释掉即可
--sys.timerStart(ril.request, 5000, 'AT+CPBS="ON"')
--sys.timerStart(ril.request, 6000, 'AT+CPBW=1,"+8618888888888",145')

-- SIM 自动切换开关
ril.request("AT*SIMAUTO=1")

-- SIM 热插拔
pins.setup(23, function(msg)
    if msg == cpu.INT_GPIO_POSEDGE then
        log.info("SIM_DETECT", "插卡")
        rtos.notify_sim_detect(1, 1)
        -- 查询本机号码
        sys.timerStart(ril.request, 1000, "AT+CNUM")
        -- 发送插卡通知
        sys.timerStart(util_notify.add, 2000, "#SIM_INSERT")
    else
        log.info("SIM_DETECT", "拔卡")
        rtos.notify_sim_detect(1, 0)
    end
end, pio.PULLUP)

-- 开机通知独立协程：只要网络附着成功（即使 IP_READY_IND 还没完全分发），第一时间抢发
sys.taskInit(function()
    -- 将超时由 2 分钟缩短为 45 秒，避免死等
    local result = sys.waitUntil("IP_READY_IND", 45000)
    if result and nvm.get("BOOT_NOTIFY") then
        -- 移除原本所有的杂务，只做通知
        log.info("main", "网络极速就绪，准备发送开机通知")
        util_notify.add("#BOOT_" .. rtos.poweron_reason())
    end
end)

-- 杂务初始化延后处理，避免抢占网络带宽资源
sys.taskInit(function()
    sys.waitUntil("IP_READY_IND", 60000)
    -- 为了给开机通知让路，其他弱实时性任务延后 3 秒执行
    sys.wait(3000)

    -- 定时查询流量
    if config.QUERY_TRAFFIC_INTERVAL and config.QUERY_TRAFFIC_INTERVAL >= 1000 * 60 then
        sys.timerLoopStart(util_mobile.queryTraffic, config.QUERY_TRAFFIC_INTERVAL)
    end

    -- 开机同步时间
    util_ntp.sync()
    sys.timerLoopStart(util_ntp.sync, 1000 * 30)
end)

-- 头部引入util_websocket
local util_websocket = require "util_websocket"

-- 任务初始化中启动与服务端连接
sys.taskInit(function()
    -- ...追加此处代码到网络启动成功后
    if config.WEBSOCKET_URL and config.WEBSOCKET_URL ~= "" then
        log.info("main", "WebSocket URL 已配置，开始启动WebSocket连接。")
        util_websocket.start()
    end
    -- ...追加此处代码到网络启动成功后
end)

-- 验证 PIN 码
sys.subscribe("SIM_IND", function(msg)
    if msg == "SIM_PIN" then
        util_mobile.pinVerify()
    end
end)

-- 系统初始化
sys.init(0, 0)
sys.run()

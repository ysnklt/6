<script setup lang="ts">
import { ref, onMounted, onUnmounted, computed, nextTick } from 'vue'
import { showToast, showConfirmDialog, showLoadingToast } from 'vant'
import { useRoute, useRouter } from 'vue-router'
import request from '@/utils/request'

const route = useRoute()
const router = useRouter()

// ==== 导航栏吸顶适配逻辑 ====
const fixedStyle = ref({ width: '100%', left: '0px', top: '46px' })

const updateFixedStyle = () => {
  const navBarEl = document.querySelector('.van-nav-bar--fixed') || document.querySelector('.van-nav-bar')
  if (navBarEl) {
    const rect = navBarEl.getBoundingClientRect()
    fixedStyle.value = {
      width: `${rect.width}px`,
      left: `${rect.left}px`,
      top: `${rect.bottom}px` 
    }
  }
}

// ==== 数据状态 ====
const list = ref<any[]>([])
const loading = ref(false)
const deviceImei = ref('')
const devicePhone = ref('')

const keyword = ref('')
const dateRangeText = ref('')
const showCalendar = ref(false)
const filterDates = ref<Date[]>([])
const unconfirmedDates = ref<Date[]>([])
const calendarRef = ref<any>(null)

// 管理模式
const isManageMode = ref(false)
const selectedIds = ref<string[]>([])

// ==== 解决找不到名称 "ws" 的报错 ====
let ws: WebSocket | null = null;

// ==== 增强版音频播放控制 (支持放大4倍与提取精确时长) ====
const audioPlayer = ref<HTMLAudioElement | null>(null)
const playingId = ref<string | null>(null)
const currentPlayingItem = ref<any>(null) // 记录当前正在播放的项，用于回写时长

let audioCtx: AudioContext | null = null
let gainNode: GainNode | null = null
let isAudioAmplified = false

// 初始化 Web Audio API，放大4倍音量
const setupAudioAmplifier = () => {
  if (isAudioAmplified || !audioPlayer.value) return
  try {
    const AudioContextClass = window.AudioContext || (window as any).webkitAudioContext
    audioCtx = new AudioContextClass()
    const source = audioCtx.createMediaElementSource(audioPlayer.value)
    gainNode = audioCtx.createGain()
    gainNode.gain.value = 4.0 // 【核心】：音量放大 4 倍
    source.connect(gainNode)
    gainNode.connect(audioCtx.destination)
    isAudioAmplified = true
  } catch (e) {
    console.error("Web Audio API 初始化失败", e)
  }
}

// 音频元数据加载完毕，获取精准时长
const onAudioLoaded = (e: Event) => {
  const target = e.target as HTMLAudioElement
  if (currentPlayingItem.value && target.duration) {
    currentPlayingItem.value.duration = target.duration // 回写实际时长
  }
}

// 将秒数转换为 "X分Y秒" 或 "Y秒"
const formatDuration = (sec: number | string) => {
  const numSec = Number(sec)
  if (!numSec || isNaN(numSec) || numSec === Infinity || numSec === 0) return '未知时长'
  const m = Math.floor(numSec / 60)
  const s = Math.floor(numSec % 60)
  return m > 0 ? `${m}分${s}秒` : `${s}秒`
}

const playAudio = (item: any) => {
  if (!audioPlayer.value) return
  
  // 必须在用户点击交互后才能恢复/初始化 AudioContext
  setupAudioAmplifier()
  if (audioCtx && audioCtx.state === 'suspended') audioCtx.resume()

  const audioSrc = item.audioUrl || item.audio
  if (!audioSrc) {
    showToast('该记录无录音文件')
    return
  }
  
  if (playingId.value === item.record_id) {
    audioPlayer.value.pause()
    playingId.value = null
    currentPlayingItem.value = null
  } else {
    currentPlayingItem.value = item
    audioPlayer.value.src = audioSrc
    audioPlayer.value.play()
    playingId.value = item.record_id
  }
}

const onAudioEnded = () => {
  playingId.value = null
  currentPlayingItem.value = null
}

const onAudioError = () => {
  playingId.value = null
  showToast('录音文件加载失败')
}

// 动态高亮关键词
const highlightKeywords = ref(['验证码', '安全码', '随机码', '密码'])

// 获取动态配置
async function fetchDeviceConfig() {
  if (!deviceImei.value) return
  try {
    const res = await request.get(`/api/device-config?imei=${deviceImei.value}`) as any
    if (res.success && res.data.keywords) {
      highlightKeywords.value = res.data.keywords
    }
  } catch (error) {
    console.error(error)
  }
}

// 时间窗下发指令
const openDynamicWindow = async () => {
  showConfirmDialog({
    title: '开启特权窗口',
    message: '开启后，120秒内进来的第一个电话将被强制接听并录音，确定开启吗？',
  }).then(async () => {
    const toast = showLoadingToast({ message: '下发指令中...' })
    try {
      await request.post('/executeTask', { imei: deviceImei.value, task: 'OPEN_WINDOW' })
      toast.close()
      showToast('已开启 120s 接听特权窗口')
    } catch (e) {
      toast.close()
      showToast('指令下发失败')
    }
  }).catch(() => {})
}

onMounted(() => {
  // ==== 优化：避免 JSON.stringify 传参，降低路由开销及异常概率 ====
  if (route.query.imei) {
    deviceImei.value = route.query.imei as string;
    devicePhone.value = (route.query.phone as string) || '';
  } else {
    const deviceStr = route.query.device as string
    if (deviceStr) {
      try {
        const device = JSON.parse(deviceStr)
        deviceImei.value = device.imei
        devicePhone.value = device.phone
      } catch (error) {
        console.error("设备参数解析异常", error)
      }
    }
  }
  
  fetchDeviceConfig() // 获取动态关键词配置
  fetchCallRecords()

  nextTick(() => {
    updateFixedStyle()
    window.addEventListener('resize', updateFixedStyle)
  })

  // ==== 优化：建立 WebSocket 通道，改 "拉模式" 为 "推模式" ====
  initWebSocket();
})

const initWebSocket = () => {
  const protocol = window.location.protocol === 'https:' ? 'wss:' : 'ws:';
  const wsUrl = `${protocol}//${window.location.host}/websocket`;
  ws = new WebSocket(wsUrl);
  
  ws.onopen = () => {
    ws?.send(JSON.stringify({ type: 'web_client_login' })); // 注册为前端推送客户端
  };
  
  ws.onmessage = (event) => {
    try {
      const res = JSON.parse(event.data);
      // 当有新录音或录音极速翻译完成时，直接更新本地状态，无需再次 HTTP 抓取
      if (res.type === 'new_record' && res.payload) {
        const idx = list.value.findIndex(item => item.record_id === res.payload.record_id);
        if (idx !== -1) {
          list.value[idx] = { ...list.value[idx], ...res.payload }; // 更新翻译内容
        } else {
          list.value.unshift({ ...res.payload, expanded: false, inBlacklist: false }); // 插入新记录
        }
      }
    } catch (e) {
      // 忽略解析错误
    }
  };
};

onUnmounted(() => {
  window.removeEventListener('resize', updateFixedStyle)
  if (ws) ws.close()
})

// ==== 接入真实服务端数据 ====
async function fetchCallRecords() {
  if (!deviceImei.value) return
  loading.value = true
  try {
    const res = await request.get(`/api/record-history?imei=${deviceImei.value}`) as any
    if (res.success) {
      const mappedData = res.data.map((item: any) => {
        const oldItem = list.value.find(o => o.record_id === item.record_id)
        return {
          ...item,
          expanded: oldItem ? oldItem.expanded : false,
          duration: oldItem ? oldItem.duration : (item.duration || 0),
          inBlacklist: item.inBlacklist || false 
        }
      })
      
      // 核心修改：利用已有的 parseTime 方法按时间戳进行降序排序 (新的在上面)
      list.value = mappedData.sort((a: any, b: any) => parseTime(b.time) - parseTime(a.time))
      
      selectedIds.value = []
    }
  } catch (error) {
    showToast('获取录音记录失败')
  } finally {
    loading.value = false
  }
}

// ==== 时间解析与筛选 ====
const parseTime = (timeStr: string) => {
  if (!timeStr) return 0
  const normalStr = timeStr.replace(/-/g, '/')
  const time = new Date(normalStr).getTime()
  return isNaN(time) ? 0 : time
}

const filteredList = computed(() => {
  return list.value.filter(item => {
    // 日期筛选
    if (filterDates.value.length === 2) {
      const itemTime = parseTime(item.time)
      const startTime = filterDates.value[0].getTime()
      const endTime = filterDates.value[1].getTime() + 86400000 - 1
      if (itemTime === 0 || itemTime < startTime || itemTime > endTime) {
        return false
      }
    }
    // 关键词筛选（号码或翻译内容）
    if (keyword.value.trim()) {
      const kws = keyword.value.trim().split(/\s+/)
      const targetStr = `${item.caller || item.phone} ${item.content || item.text}`.toLowerCase()
      for (const kw of kws) {
        if (!targetStr.includes(kw.toLowerCase())) return false
      }
    }
    return true
  })
})

// ==== 日历交互 ====
const openCalendar = () => {
  unconfirmedDates.value = [...filterDates.value]
  showCalendar.value = true
}

const onConfirmDate = (values: Date[]) => {
  filterDates.value = values
  dateRangeText.value = `${values[0].toLocaleDateString()} - ${values[1].toLocaleDateString()}`
  showCalendar.value = false
}

const onSelectDate = (values: Date[]) => {
  if (!values || values.length === 0) return
  if (unconfirmedDates.value.length === 1 && values.length === 2) {
    const isSameDayClicked = values[0].getTime() === values[1].getTime()
    const isMatchingStart = unconfirmedDates.value[0].getTime() === values[0].getTime()
    if (isSameDayClicked && isMatchingStart) {
      clearDateFilter()
      showCalendar.value = false
      showToast('已取消筛选')
      return
    }
  }
  unconfirmedDates.value = [...values]
}

const clearDateFilter = () => {
  filterDates.value = []
  dateRangeText.value = ''
  unconfirmedDates.value = []
  if (calendarRef.value) calendarRef.value.reset()
}

// ==== 管理与批量删除 ====
const toggleManage = () => {
  isManageMode.value = !isManageMode.value
  if (!isManageMode.value) selectedIds.value = []
}

const selectAll = () => {
  if (selectedIds.value.length === filteredList.value.length) {
    selectedIds.value = [] 
  } else {
    selectedIds.value = filteredList.value.map(item => item.record_id) 
  }
}

const deleteSelected = async () => {
  if (selectedIds.value.length === 0) {
    showToast('请先选择要删除的录音')
    return
  }
  showConfirmDialog({
    title: '删除确认',
    message: `确认要彻底删除选中的 ${selectedIds.value.length} 条录音记录吗？`,
  }).then(async () => {
    const toast = showLoadingToast({ message: '删除中...', forbidClick: true })
    try {
      // 【修改】：使用专门的录音删除接口
      await request.post('/api/record-history/delete', { imei: deviceImei.value, ids: selectedIds.value })
      toast.close()
      showToast('删除成功')
      isManageMode.value = false
      fetchCallRecords()
    } catch (error) {
      toast.close()
      showToast('删除时发生网络错误')
    }
  }).catch(() => {})
}

// ==== 业务操作：黑名单 ====
const toggleBlacklist = (item: any) => {
  const action = item.inBlacklist ? '移除' : '加入'
  showConfirmDialog({
    title: '提示',
    message: `确定要将 ${item.caller || item.phone} ${action}黑名单吗？`,
  }).then(async () => {
    item.inBlacklist = !item.inBlacklist
    showToast(`已${action}黑名单`)
  }).catch(() => {})
}

// ==== 翻译多关键词动态高亮 ====
const highlightContent = (text: string) => {
  if (!text) return ''
  const reg = new RegExp(`(${highlightKeywords.value.join('|')})`, 'g')
  return text.replace(reg, `<span class="text-red-500 font-bold bg-red-50 px-1 rounded mx-0.5">$1</span>`)
}
</script>

<template>
  <div class="history-page bg-gray-50 min-h-screen pb-16 relative mx-auto">
    
    <van-nav-bar 
      title="通话录音" left-arrow fixed placeholder 
      @click-left="router.back()" 
      :right-text="isManageMode ? '取消' : '管理'"
      @click-right="toggleManage"
    />
    
    <div 
      class="fixed z-20 bg-white shadow-sm border-b border-gray-100 pb-1" 
      :style="fixedStyle"
    >
      <van-search v-model="keyword" placeholder="搜索号码或翻译内容" />
      
      <van-field
        v-model="dateRangeText" is-link readonly label="日期筛选" placeholder="点击选择时间段"
        @click="openCalendar"
      >
        <template #button>
          <span class="text-blue-500 text-[13px] active:opacity-50 px-2 ml-1" @click.stop="clearDateFilter">重置</span>
        </template>
      </van-field>
    </div>

    <div class="h-[100px] w-full"></div>

    <van-calendar 
      ref="calendarRef"
      v-model:show="showCalendar" type="range" 
      allow-same-day
      @confirm="onConfirmDate" 
      @select="onSelectDate"
      :min-date="new Date(2020, 0, 1)" 
      :max-date="new Date(2035, 11, 31)" 
    />

    <van-floating-bubble
      v-if="!isManageMode"
      axis="xy"
      icon="clock-o"
      class="opacity-90 shadow-lg z-50"
      @click="openDynamicWindow"
    />

    <van-pull-refresh v-model="loading" @refresh="fetchCallRecords" class="min-h-[calc(100vh-146px)]" :style="{ width: fixedStyle.width, marginLeft: `calc(50% - (${fixedStyle.width} / 2))` }">
      
      <div v-if="filteredList.length === 0 && !loading" class="flex justify-center items-center h-[50vh]">
        <van-empty description="未找到相关的录音记录" />
      </div>
      
      <van-checkbox-group v-model="selectedIds" class="w-full mt-3">
        <van-cell-group inset class="mb-3 shadow-sm transition-all" v-for="item in filteredList" :key="item.record_id">
          
          <van-cell :border="false" class="bg-white">
            <template #title>
              <div class="flex justify-between items-center mb-1">
                <div class="flex items-center gap-2">
                  <van-checkbox v-show="isManageMode" :name="item.record_id" @click.stop />
                  <span class="text-[15px] text-gray-800 font-bold tracking-wide">
                    {{ item.caller || item.phone }}
                  </span>
                </div>
                <div class="flex items-center gap-3">
                  <span class="text-[12px] text-gray-400 font-medium">
                    {{ item.time }}
                  </span>
                  <div class="p-1 active:opacity-50 transition-opacity flex items-center" @click.stop="toggleBlacklist(item)">
                    <van-icon 
                      :name="item.inBlacklist ? 'minus' : 'plus'" 
                      :color="item.inBlacklist ? '#1989fa' : '#ee0a24'" 
                      size="20"
                    />
                  </div>
                </div>
              </div>
            </template>
            
            <template #label>
              <div class="mt-2">
                <div class="flex items-center justify-between bg-gray-50/80 p-2.5 rounded-lg border border-gray-100">
                  <div class="flex items-center gap-2">
                    <span class="text-gray-700 font-medium text-[13px]">通话录音</span>
                    <span class="text-gray-400 text-[12px] ml-1">{{ formatDuration(item.duration) }}</span>
                  </div>
                  
                  <div class="flex items-center gap-5 pr-1">
                    <van-icon 
                      :name="playingId === item.record_id ? 'pause-circle' : 'play-circle'" 
                      size="24" 
                      color="#1989fa"
                      class="active:opacity-60 transition-colors"
                      @click.stop="playAudio(item)"
                    />
                    <van-icon 
                      :name="item.expanded ? 'arrow-up' : 'arrow-down'" 
                      size="18"
                      color="#999"
                      class="active:bg-gray-200 rounded p-0.5 transition-all"
                      @click.stop="item.expanded = !item.expanded" 
                    />
                  </div>
                </div>

                <div 
                  v-show="item.expanded" 
                  class="mt-2 p-3 text-[13px] text-gray-700 bg-blue-50/40 rounded-lg border border-blue-100/50 leading-relaxed tracking-wide transition-all"
                >
                  <div v-if="item.content || item.text" v-html="highlightContent(item.content || item.text)"></div>
                  <div v-else class="text-gray-400 italic">正在翻译或暂无内容...</div>
                </div>
              </div>
            </template>
          </van-cell>

        </van-cell-group>
      </van-checkbox-group>
    </van-pull-refresh>

    <van-action-bar v-show="isManageMode" class="shadow-[0_-2px_10px_rgba(0,0,0,0.05)] z-50">
      <van-action-bar-button type="default" text="全选 / 反选" @click="selectAll" />
      <van-action-bar-button type="danger" :text="`删除所选 (${selectedIds.length})`" @click="deleteSelected" />
    </van-action-bar>

    <audio ref="audioPlayer" @loadedmetadata="onAudioLoaded" @ended="onAudioEnded" @error="onAudioError"></audio>
  </div>
</template>

<route lang="json5">
{
  name: 'call',
  meta: { title: '通话录音' },
}
</route>

<style scoped>
/* 确保 v-html 内的高亮标签样式能够正确挂载 */
:deep(.text-red-500) {
  color: #ee0a24;
}
:deep(.bg-red-50) {
  background-color: #fef2f2;
}
:deep(.font-bold) {
  font-weight: 700;
}
:deep(.px-1) {
  padding-left: 0.25rem;
  padding-right: 0.25rem;
}
:deep(.mx-0\.5) {
  margin-left: 0.125rem;
  margin-right: 0.125rem;
}
:deep(.rounded) {
  border-radius: 0.25rem;
}
/* 去除单元格默认边框，让界面更清爽 */
:deep(.van-cell::after) {
  border-bottom: none;
}
</style>
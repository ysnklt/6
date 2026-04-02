<script setup lang="ts">
import { ref, onMounted, onUnmounted, computed, nextTick } from 'vue'
import { showToast, showConfirmDialog, showLoadingToast } from 'vant'
import { useRoute, useRouter } from 'vue-router'
import request from '@/utils/request'

const route = useRoute()
const router = useRouter()

// ==== 终极修复 1：抛弃背景板计算，直接“克隆”原生导航栏的完美尺寸 ====
const fixedStyle = ref({ width: '100%', left: '0px', top: '46px' })

const updateFixedStyle = () => {
  // 直接抓取表现最完美的 Vant 导航栏元素
  const navBarEl = document.querySelector('.van-nav-bar--fixed') || document.querySelector('.van-nav-bar')
  if (navBarEl) {
    const rect = navBarEl.getBoundingClientRect()
    fixedStyle.value = {
      width: `${rect.width}px`,
      left: `${rect.left}px`,
      // 获取导航栏的底部坐标作为我们的 top，这样甚至连 iOS 刘海屏的高度变化都能完美适配！
      top: `${rect.bottom}px` 
    }
  }
}

const list = ref<any[]>([])
const loading = ref(false)
const deviceImei = ref('')
const devicePhone = ref('')

const keyword = ref('')
const dateRangeText = ref('')
const showCalendar = ref(false)
const filterDates = ref<Date[]>([])

// 仅记录当前日历面板中“未确认”的选择状态
const unconfirmedDates = ref<Date[]>([])

const calendarRef = ref<any>(null)
const isManageMode = ref(false)
const selectedIds = ref<string[]>([])

let ws: WebSocket | null = null;

onMounted(() => {
  // ==== 优化：避免 JSON.stringify 传参 ====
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
  fetchHistorySms()

  // 挂载后等待 DOM 渲染完毕，执行一次尺寸同步
  nextTick(() => {
    updateFixedStyle()
    window.addEventListener('resize', updateFixedStyle)
  })

  initWebSocket();
})

const initWebSocket = () => {
  const protocol = window.location.protocol === 'https:' ? 'wss:' : 'ws:';
  const wsUrl = `${protocol}//${window.location.host}/websocket`;
  ws = new WebSocket(wsUrl);
  
  ws.onopen = () => {
    ws?.send(JSON.stringify({ type: 'web_client_login' }));
  };
  
  ws.onmessage = (event) => {
    try {
      const res = JSON.parse(event.data);
      // 当收到对应设备的新短信推送时，直接插入列表头部
      if (res.type === 'new_sms' && res.payload) {
        if (!devicePhone.value || res.payload.receiver === devicePhone.value || !res.payload.receiver) {
          list.value.unshift({ ...res.payload, expanded: false });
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

async function fetchHistorySms() {
  if (!deviceImei.value) return
  loading.value = true
  try {
    const res = await request.get(`/api/sms-history?imei=${deviceImei.value}&phone=${devicePhone.value}`) as any
    if (res.success) {
      list.value = res.data.map((item: any) => ({ ...item, expanded: false }))
      selectedIds.value = []
    }
  } catch (error) {
    showToast('获取历史记录失败')
  } finally {
    loading.value = false
  }
}

const parseTime = (timeStr: string) => {
  if (!timeStr) return 0
  const nitzMatch = timeStr.match(/^(\d{2})\/(\d{2})\/(\d{2}),(\d{2}):(\d{2}):(\d{2})/)
  if (nitzMatch) {
    const [, yy, mm, dd, h, m, s] = nitzMatch
    return new Date(`20${yy}-${mm}-${dd}T${h}:${m}:${s}`).getTime()
  }
  const normalStr = timeStr.replace(/-/g, '/')
  const time = new Date(normalStr).getTime()
  return isNaN(time) ? 0 : time
}

const filteredList = computed(() => {
  return list.value.filter(item => {
    if (filterDates.value.length === 2) {
      const itemTime = parseTime(item.time)
      const startTime = filterDates.value[0].getTime()
      const endTime = filterDates.value[1].getTime() + 86400000 - 1
      if (itemTime === 0 || itemTime < startTime || itemTime > endTime) {
        return false
      }
    }
    if (keyword.value.trim()) {
      const kws = keyword.value.trim().split(/\s+/)
      const targetStr = `${item.sender} ${item.content}`.toLowerCase()
      for (const kw of kws) {
        if (!targetStr.includes(kw.toLowerCase())) return false
      }
    }
    return true
  })
})

const openCalendar = () => {
  unconfirmedDates.value = [...filterDates.value]
  showCalendar.value = true
}

const onConfirmDate = (values: Date[]) => {
  filterDates.value = values
  dateRangeText.value = `${values[0].toLocaleDateString()} - ${values[1].toLocaleDateString()}`
  showCalendar.value = false
}

// ==== 问题二完美逻辑：只有在单点开始状态下，再次点击该天取消 ====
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
  if (calendarRef.value) {
    calendarRef.value.reset()
  }
}

const toggleManage = () => {
  isManageMode.value = !isManageMode.value
  if (!isManageMode.value) selectedIds.value = []
}

const selectAll = () => {
  if (selectedIds.value.length === filteredList.value.length) {
    selectedIds.value = [] 
  } else {
    selectedIds.value = filteredList.value.map(item => item.msg_id) 
  }
}

const deleteSelected = async () => {
  if (selectedIds.value.length === 0) {
    showToast('请先选择要删除的短信')
    return
  }

  showConfirmDialog({
    title: '删除确认',
    message: `确认要彻底删除选中的 ${selectedIds.value.length} 条短信吗？（将从设备和服务器双端移除）`,
  }).then(async () => {
    const toast = showLoadingToast({ message: '双端删除中...', forbidClick: true })
    try {
      await request.post('/api/sms-history/delete', { imei: deviceImei.value, msgIds: selectedIds.value })
      await request.post('/executeTask', { imei: deviceImei.value, task: 'delete_history_sms', msg_ids: selectedIds.value })
      toast.close()
      showToast('删除成功')
      isManageMode.value = false
      fetchHistorySms()
    } catch (error) {
      toast.close()
      showToast('删除时发生网络错误')
    }
  }).catch(() => {})
}

const copyText = (text: string, typeName: string) => {
  if (navigator.clipboard && window.isSecureContext) {
    navigator.clipboard.writeText(text).then(() => showToast(`${typeName} 复制成功`)).catch(() => fallbackCopy(text, typeName))
  } else { fallbackCopy(text, typeName) }
}

const fallbackCopy = (text: string, typeName: string) => {
  const input = document.createElement('textarea')
  input.value = text; input.style.position = 'fixed'; document.body.appendChild(input); input.select()
  try { document.execCommand('copy'); showToast(`${typeName} 复制成功`) } catch (err) { showToast('复制失败') }
  document.body.removeChild(input)
}
</script>

<template>
  <div class="history-page bg-gray-50 min-h-screen pb-16 relative mx-auto">
    
    <van-nav-bar 
      title="历史短信" left-arrow fixed placeholder 
      @click-left="router.back()" 
      :right-text="isManageMode ? '取消' : '管理'"
      @click-right="toggleManage"
    />
    
    <div 
      class="fixed z-20 bg-white shadow-sm border-b border-gray-100 pb-1" 
      :style="fixedStyle"
    >
      <van-search v-model="keyword" placeholder="多重关键词请用空格隔开 (搜内容/号码)" />
      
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

    <van-pull-refresh v-model="loading" @refresh="fetchHistorySms" class="min-h-[calc(100vh-146px)]" :style="{ width: fixedStyle.width, marginLeft: `calc(50% - (${fixedStyle.width} / 2))` }">
      <div v-if="filteredList.length === 0 && !loading" class="flex justify-center items-center h-[50vh]">
        <van-empty description="未找到相关的历史短信" />
      </div>
      
      <van-checkbox-group v-model="selectedIds" class="w-full mt-3">
        <van-cell-group inset class="mb-3 shadow-sm transition-all" v-for="item in filteredList" :key="item.msg_id">
          
          <van-cell :border="false" class="bg-white">
            <template #title>
              <div class="flex justify-between items-center mb-1">
                <div class="flex items-center gap-2">
                  <van-checkbox v-show="isManageMode" :name="item.msg_id" @click.stop />
                  <span class="text-[14px] text-gray-800 font-bold active:opacity-50" @click="copyText(item.sender, '号码')">
                    {{ item.sender }}
                  </span>
                </div>
                <div class="text-[12px] text-gray-500 active:opacity-50" @click="copyText(item.time, '时间')">
                  {{ item.time }}
                </div>
              </div>
            </template>
            
            <template #label>
              <div>
                <div 
                  :class="['text-[14px] text-gray-600 break-all whitespace-pre-wrap active:opacity-50 mt-1 leading-relaxed transition-all', { 'line-clamp-2': !item.expanded }]" 
                  @click="copyText(item.content, '内容')"
                >
                  {{ item.content }}
                </div>
                <div v-if="item.content.length > 50 || item.content.includes('\n')" class="text-right mt-1">
                  <span class="text-blue-500 text-[12px] p-1 active:opacity-50" @click.stop="item.expanded = !item.expanded">
                    {{ item.expanded ? '收起' : '查看详情' }}
                  </span>
                </div>
              </div>
            </template>
          </van-cell>

        </van-cell-group>
      </van-checkbox-group>
    </van-pull-refresh>

    <van-action-bar v-show="isManageMode" class="shadow-[0_-2px_10px_rgba(0,0,0,0.05)]">
      <van-action-bar-button type="default" text="全选 / 反选" @click="selectAll" />
      <van-action-bar-button type="danger" :text="`删除所选 (${selectedIds.length})`" @click="deleteSelected" />
    </van-action-bar>
  </div>
</template>

<route lang="json5">
{
  name: 'historySms',
  meta: { title: '历史短信' },
}
</route>

<style scoped>
/* 去除单元格默认边框，让界面更清爽 */
:deep(.van-cell::after) {
  border-bottom: none;
}
</style>
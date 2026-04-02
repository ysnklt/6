<script setup lang="ts">
import { ref, onMounted, onUnmounted, computed, nextTick } from 'vue'
import { showToast, showConfirmDialog, showLoadingToast } from 'vant'
import { useRoute, useRouter } from 'vue-router'
import request from '@/utils/request'

const route = useRoute()
const router = useRouter()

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
  fetchHistoryCall()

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
      // 当收到对应设备的新来电推送时，直接插入列表头部
      if (res.type === 'new_call' && res.payload) {
        if (!devicePhone.value || res.payload.receiver === devicePhone.value || !res.payload.receiver) {
          list.value.unshift({ ...res.payload });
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

async function fetchHistoryCall() {
  if (!deviceImei.value) return
  loading.value = true
  try {
    const res = await request.get(`/api/call-history?imei=${deviceImei.value}&phone=${devicePhone.value}`) as any
    if (res.success) {
      // 增加按时间降序排序
      list.value = res.data.sort((a: any, b: any) => parseTime(b.time) - parseTime(a.time))
      selectedIds.value = []
    }
  } catch (error) {
    showToast('获取来电记录失败')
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

// ==== 新增：解析来电动作及对应颜色 ====
// 兼容设备端传过来的是数字 "0"~"4" 或是 中文字符串
const getActionDisplay = (action: string | number) => {
  const actStr = String(action);
  if (actStr === '0' || actStr === '无操作') {
    return { text: '无操作', colorClass: 'bg-gray-100 text-gray-500' };
  }
  if (actStr === '1' || actStr === '自动接听') {
    return { text: '自动接听', colorClass: 'bg-green-50 text-green-600' };
  }
  if (actStr === '2' || actStr === '挂断') {
    return { text: '已挂断', colorClass: 'bg-red-50 text-red-500' };
  }
  if (actStr === '3' || actStr === '自动接听后挂断') {
    return { text: '自动接听后挂断', colorClass: 'bg-orange-50 text-orange-500' };
  }
  if (actStr === '4' || actStr === '等待30秒后自动接听') {
    return { text: '等待30秒后接听', colorClass: 'bg-blue-50 text-blue-500' };
  }
  
  // 兜底匹配：如果设备端传来了其他格式的文字
  if (actStr.includes('挂断') || actStr.includes('拒接')) return { text: actStr, colorClass: 'bg-red-50 text-red-500' };
  if (actStr.includes('接听') || actStr.includes('已接')) return { text: actStr, colorClass: 'bg-green-50 text-green-600' };
  return { text: actStr, colorClass: 'bg-gray-100 text-gray-600' };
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
      // 把状态经过解析后的中文文本也加入搜索匹配目标
      const actionText = getActionDisplay(item.action).text
      const targetStr = `${item.caller} ${actionText}`.toLowerCase()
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
    selectedIds.value = filteredList.value.map(item => item.record_id) 
  }
}

const deleteSelected = async () => {
  if (selectedIds.value.length === 0) {
    showToast('请先选择要删除的记录')
    return
  }

  showConfirmDialog({
    title: '删除确认',
    message: `确认要彻底删除选中的 ${selectedIds.value.length} 条来电记录吗？（将从设备和服务器双端移除）`,
  }).then(async () => {
    const toast = showLoadingToast({ message: '双端删除中...', forbidClick: true })
    try {
      await request.post('/api/call-history/delete', { imei: deviceImei.value, recordIds: selectedIds.value })
      await request.post('/executeTask', { imei: deviceImei.value, task: 'delete_history_call', record_ids: selectedIds.value })
      toast.close()
      showToast('删除成功')
      isManageMode.value = false
      fetchHistoryCall()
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
      title="来电记录" left-arrow fixed placeholder 
      @click-left="router.back()" 
      :right-text="isManageMode ? '取消' : '管理'"
      @click-right="toggleManage"
    />
    
    <div 
      class="fixed z-20 bg-white shadow-sm border-b border-gray-100 pb-1" 
      :style="fixedStyle"
    >
      <van-search v-model="keyword" placeholder="多重关键词请用空格隔开 (搜号码/动作)" />
      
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

    <van-pull-refresh v-model="loading" @refresh="fetchHistoryCall" class="min-h-[calc(100vh-146px)]" :style="{ width: fixedStyle.width, marginLeft: `calc(50% - (${fixedStyle.width} / 2))` }">
      <div v-if="filteredList.length === 0 && !loading" class="flex justify-center items-center h-[50vh]">
        <van-empty description="未找到相关的来电记录" />
      </div>
      
      <van-checkbox-group v-model="selectedIds" class="w-full mt-3">
        <van-cell-group inset class="mb-3 shadow-sm transition-all" v-for="item in filteredList" :key="item.record_id">
          
          <van-cell :border="false" class="bg-white">
            <template #title>
              <div class="flex justify-between items-center mb-1">
                <div class="flex items-center gap-2">
                  <van-checkbox v-show="isManageMode" :name="item.record_id" @click.stop />
                  <span class="text-[15px] text-gray-800 font-bold tracking-wide active:opacity-50" @click="copyText(item.caller, '号码')">
                    {{ item.caller }}
                  </span>
                </div>
                <div class="flex items-center gap-3">
                  <span class="text-[12px] text-gray-400 font-medium active:opacity-50" @click="copyText(item.time, '时间')">
                    {{ item.time }}
                  </span>
                </div>
              </div>
            </template>
            
            <template #label>
              <div class="mt-2">
                <div class="flex items-center justify-between bg-gray-50/80 p-2.5 rounded-lg border border-gray-100">
                  <div class="flex items-center gap-2">
                    <span class="text-gray-700 font-medium text-[13px]">通话动作</span>
                  </div>
                  
                  <div class="flex items-center pr-1">
                    <span :class="['px-2 py-1 rounded text-[12px] font-medium tracking-wide', getActionDisplay(item.action).colorClass]">
                      {{ getActionDisplay(item.action).text }}
                    </span>
                  </div>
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
  name: 'historyCall',
  meta: { title: '来电记录' },
}
</route>

<style scoped>
/* 去除单元格默认边框，让界面更清爽 */
:deep(.van-cell::after) {
  border-bottom: none;
}
</style>
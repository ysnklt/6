<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref } from 'vue'
import { showToast } from 'vant'
import request from '@/utils/request'
import { useRouter } from 'vue-router'

interface Device {
  imei: string
  phone: string
  connected: boolean
  lastSeen: number
}

const deviceList = ref<Device[]>([])
const loading = ref(false)
const refreshing = ref(false)
const router = useRouter()
const searchQuery = ref('')

let ws: WebSocket | null = null;

// 过滤后的设备列表
const filteredDevices = computed(() => {
  if (!searchQuery.value)
    return deviceList.value

  const query = searchQuery.value.toLowerCase()
  return deviceList.value.filter(device =>
    device.imei.toLowerCase().includes(query)
    || (device.phone && device.phone.toLowerCase().includes(query)),
  )
})

// 跳转到控制页面
function goToControl(device: Device) {
  router.push({
    path: '/control',
    query: { device: JSON.stringify(device) },
  })
}

// 获取设备列表
async function fetchDeviceList(isRefresh = false) {
  loading.value = true
  try {
    const response = await request.get<Device[]>('/userPool')
    deviceList.value = response as unknown as Device[]
  }
  catch (error) {
    showToast('获取设备列表失败')
    console.error('获取设备列表失败:', error)
  }
  finally {
    loading.value = false
    if (isRefresh)
      refreshing.value = false
  }
}

// 下拉刷新
function onRefresh() {
  refreshing.value = true
  fetchDeviceList(true)
}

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
      // 监听设备状态变更
      if (res.type === 'device_status' && res.payload) {
        const { imei, connected, phone, lastSeen } = res.payload;
        const idx = deviceList.value.findIndex(d => d.imei === imei);
        if (idx !== -1) {
          deviceList.value[idx].connected = connected;
          if (phone) deviceList.value[idx].phone = phone;
          if (lastSeen) deviceList.value[idx].lastSeen = lastSeen;
        } else {
          // 如果是列表中不存在的新设备上线，直接重新拉取一次列表
          fetchDeviceList();
        }
      }
    } catch (e) {
      // 解析错误忽略
    }
  };
};

onMounted(() => {
  fetchDeviceList()
  initWebSocket()
})

onUnmounted(() => {
  if (ws) ws.close()
})
</script>

<template>
  <div class="device-list">
    <template v-if="deviceList.length > 0">
      <van-search v-model="searchQuery" class="search-bar" placeholder="搜索 IMEI 或手机号" />
      <div class="list-scroll">
        <van-pull-refresh v-model="refreshing" @refresh="onRefresh">
          <van-cell-group :inset="true">
            <van-cell
              v-for="device in filteredDevices" :key="device.imei" :title="device.imei"
              :label="`No: ${device.phone || '未设置'}`" is-link @click="goToControl(device)"
            >
              <template #right-icon>
                <van-tag :type="device.connected ? 'success' : 'danger'" size="medium" round class="status-tag">
                  <span class="status-dot" :style="{ background: device.connected ? '#4ade80' : '#f56c6c' }" />
                  {{ device.connected ? 'ONLINE' : 'OFFLINE' }}
                </van-tag>
              </template>
            </van-cell>
          </van-cell-group>
        </van-pull-refresh>
      </div>
    </template>
    <template v-if="deviceList.length === 0">
      <van-empty class="custom-empty" description="暂无设备数据">
        <template #bottom>
          <van-button round type="primary" size="small" @click="fetchDeviceList">
            刷新
          </van-button>
        </template>
      </van-empty>
    </template>
  </div>
</template>

<route lang="json5">
{
  name: 'home',
  meta: {
    title: '设备列表',
  },
}
</route>

<style scoped>
.device-list {
  display: flex;
  flex-direction: column;
  height: calc(100vh - var(--van-nav-bar-height) - var(--van-tabbar-height) - 32px);
}

.van-pull-refresh {
  flex: 1;
}

.search-bar {
  margin: -16px;
  margin-bottom: 16px;
}
.van-cell {
  padding-top: 8px;
  padding-bottom: 8px;
}

.status-tag {
  display: flex;
  align-items: center;
  font-size: 13px;
  padding: 0 8px;
  border-radius: 999px;
  font-weight: 500;
  box-shadow: 0 0px 2px rgba(0, 0, 0, 0.1);
  height: 20px;
}

.status-dot {
  display: inline-block;
  width: 6px;
  height: 6px;
  border-radius: 50%;
  margin-right: 4px;
}

.van-tag--success {
  background-color: #4ade80;
}

.van-tag--danger {
  background-color: #f56c6c;
}

.custom-empty {
  padding: 32px 0;
  background-color: #fff;
}

.list-scroll {
  height: 100%;
  overflow-y: auto;
}
</style>

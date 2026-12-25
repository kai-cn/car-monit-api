import XYZ from 'ol/source/XYZ'

// 内网江西 ArcGIS 切片（原生产底图，要求 36.200.20.14:7890 可达）
export const JIANGXI_DARK_TILE_URL =
  'http://36.200.20.14:7890/arcgis/rest/services/jx/JxMapblue2021/MapServer/tile/{z}/{y}/{x}'
export const JIANGXI_LIGHT_TILE_URL =
  'http://36.200.20.14:7890/arcgis/rest/services/jx/GTJxMap2023/MapServer/tile/{z}/{y}/{x}'
export const JIANGXI_ROAD_IMAGE_URL =
  'http://36.200.20.14:7890/arcgis/rest/services/jx/rdline_theme2/MapServer'

// 公网 ArcGIS Online 街道底图（EPSG:3857，WGS84 基准无 GCJ-02 偏移），
// OpenLayers 会自动把 3857 瓦片重投影到本项目的 EPSG:4326 视图上，
// 轨迹点/门架点直接使用库里的经纬度即可对齐。
export const ONLINE_TILE_URL =
  'https://server.arcgisonline.com/ArcGIS/rest/services/World_Street_Map/MapServer/tile/{z}/{y}/{x}'

/**
 * 创建底图瓦片源。
 * 默认使用公网 ArcGIS Online（本机/无内网切片环境可正常显示）；
 * 设置环境变量 VUE_APP_MAP_TILE_MODE=jiangxi 时切回原内网江西切片（EPSG:4326 自定义 tileGrid）。
 */
export function createBaseTileSource({ isWhite, tileGrid, jiangxiUrl, jiangxiLightUrl }) {
  if (process.env.VUE_APP_MAP_TILE_MODE === 'jiangxi') {
    return new XYZ({
      tileGrid,
      projection: 'EPSG:4326',
      url: isWhite ? (jiangxiLightUrl || JIANGXI_LIGHT_TILE_URL) : (jiangxiUrl || JIANGXI_DARK_TILE_URL)
    })
  }
  return new XYZ({
    url: ONLINE_TILE_URL,
    projection: 'EPSG:3857',
    crossOrigin: 'anonymous'
  })
}

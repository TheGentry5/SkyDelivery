# SkyDelivery

餐饮外卖业务系统：商家管理端 + 用户小程序端 + Spring Boot 后端。覆盖菜品维护、套餐组合、购物车、下单支付、订单履约、营业数据统计的完整链路，管理端支持 WebSocket 来单语音提醒。

> 默认分支为 `sky`。

---

### ▍项目构成

| 目录 | 内容 |
| --- | --- |
| `Backend/sky-take-out` | Maven 多模块后端（`sky-common` / `sky-pojo` / `sky-server`） |
| `Frontend/web/nginx-1.20.2` | nginx 1.20.2 发行包 + `html/sky` 管理端构建产物，直接可跑 |
| 根目录 | uni-app 小程序端（`pages/` `components/` `uni_modules/`） |
| `数据库` | `sky.sql` 建表与初始数据、`数据库设计文档.md` |

### ▍技术栈

| 层 | 选型 |
| --- | --- |
| 后端 | Spring Boot 2.7.3 · MyBatis 2.2.0 · Druid 1.2.1 · PageHelper 1.3.0 · Knife4j 3.0.2 |
| 鉴权 | JWT（jjwt 0.9.1），管理端与用户端各自签发 |
| 存储 | MySQL 8（库 `sky_take_out`，11 张表）· Redis |
| 实时 | WebSocket（`@ServerEndpoint`），来单 / 催单推送 |
| 第三方 | 阿里云 OSS 文件存储 · 微信支付 APIv3 · 百度地图 |
| 端 | Vue + Element UI 管理端 · uni-app 小程序 · nginx 1.20.2 |

### ▍仓库结构

```
SkyDelivery/
├── Backend/sky-take-out/
│   ├── sky-common/      工具与常量（JwtUtil、AliOssUtil、WeChatPayUtil、Result、业务异常）
│   ├── sky-pojo/        entity / dto / vo
│   └── sky-server/
│       ├── controller/  admin（8 个）· user（8 个）· notify（支付回调）
│       ├── interceptor/ JwtTokenAdminInterceptor · JwtTokenUserInterceptor
│       ├── websocket/   WebSocketServer
│       ├── task/        OrderTask（订单状态定时处理）
│       ├── aspect/      AutoFillAspect（公共字段填充）
│       ├── config/      Oss / Redis / WebMvc / WebSocket
│       ├── mapper/      11 个 Mapper 接口 + resources/mapper/*.xml
│       └── resources/   application.yml · application-dev-template.yml · template/运营数据报表模板.xlsx
├── Frontend/web/nginx-1.20.2/
│   ├── conf/nginx.conf  80 端口静态站点，/api/ 反代 8080
│   └── html/sky/        管理端构建产物（含 media/reminder.mp3 来单音效）
├── pages/ components/ uni_modules/   小程序端
└── 数据库/               sky.sql · 数据库设计文档.md
```

### ▍核心实现

**双端 JWT 鉴权**：管理端令牌名 `token`（`admin-secret-key`），用户端令牌名 `authentication`（`user-secret-key`），两个拦截器分别校验并把 `empId` / `userId` 放进 `BaseContext`（ThreadLocal），后续业务直接取当前登录身份，过期时间各 7200s。

**公共字段自动填充**：自定义 `@AutoFill(OperationType.INSERT|UPDATE)` 注解 + `AutoFillAspect` 环绕切面，反射写入 `create_time` / `update_time` / `create_user` / `update_user`，避免每个 Service 手写。

**来单与催单提醒**：`WebSocketServer` 以 `/ws/{sid}` 建立连接，订单支付成功推送 `type=1`、用户催单推送 `type=2`，管理端收到后播放提示音。前端 nginx 把 `/ws/` 一并反代到后端。

**订单状态定时处理**：`OrderTask` 定时扫描，超时未支付订单自动取消并回滚库存，派送中订单超时自动置为已完成。

**统计与报表**：`ReportController` 提供营业额、用户、订单、销量 Top10 统计，`WorkSpaceController` 聚合工作台概览；报表按 `resources/template/运营数据报表模板.xlsx` 用 POI 填充后导出。

**支付闭环**：下单生成待支付订单 → 微信支付 APIv3 下单 → `PayNotifyController` 接收支付 / 退款回调并更新订单状态。回调需公网可达，本地调试用内网穿透把 `notifyUrl` 指到本机。

**统一异常与响应**：`GlobalExceptionHandler` 兜住业务异常、SQL 异常与未知异常，统一返回 `Result` 结构。

### ▍数据库

`employee` · `category` · `dish` · `dish_flavor` · `setmeal` · `setmeal_dish` · `user` · `address_book` · `shopping_cart` · `orders` · `order_detail`

字段级说明见 `数据库/数据库设计文档.md`。

### ▍本地运行

1. **建库**：MySQL 创建 `sky_take_out`，导入 `数据库/sky.sql`；启动 Redis。
2. **配置**：复制 `sky-server/src/main/resources/application-dev-template.yml` 为 `application-dev.yml`，填 MySQL / Redis 连接、OSS 与微信支付参数。`application.yml` 里所有敏感项都走 `${sky.*}` 占位，模板文件不含真实密钥。
3. **启动后端**：`mvn clean install` 后在 IDE 运行 `SkyApplication`，端口 `8080`，接口文档 `/doc.html`。
4. **启动管理端**：进入 `Frontend/web/nginx-1.20.2` 运行 `nginx.exe`，浏览器打开 `http://localhost`，`/api/` 已反代到 8080。
5. **小程序端**：用 HBuilderX / 微信开发者工具导入仓库根目录，填入自己的 appid 后运行。

### ▍说明

- 仓库内的 OSS、微信支付、百度地图配置均为占位模板，需要自备账号与证书才能跑通对应功能；未配置时其余业务不受影响。
- 管理端与小程序端为已构建产物，随仓库一起版本化以便离线部署，不含原始工程源码。
- 微信支付回调要求域名可达，本地调试需自行准备内网穿透地址并同步修改 `notifyUrl` / `refundNotifyUrl`。

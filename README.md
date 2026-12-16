# robot-lbbbd-ltg1000_b6 — LTG1000-B 六轴机械臂 Robonix 部署

目录名（catalog name）：`robonix.robot.hdu.ltg1000_b6`。

这是固定底座 **LTG1000-B** 六自由度工业机械臂的 Robonix 部署，机械臂背后是一台
**HDU / CASS** 控制柜（CODESYS）。控制柜由
[primitive-hdu-cass-plc](https://github.com/syswonder/primitive-hdu-cass-plc) 软件包通过自定义
**AA55** 二进制 TCP 协议驱动。该进程**自己持有 PLC socket**：帧、CRC、SEQ 和连接池都在包内的
`plc_sdk` 里，因此没有单独的传输原语，也没有第二段 gRPC 跳转。提供方实现五条
`robonix/primitive/hdu_cass_plc/*` 契约——`get_state`、`move`、`home` 走 gRPC 与 MCP，
`power_on` / `power_off` **只走 MCP**。正解与逆解都在 PLC 内完成，本层不做任何坐标换算。

![LTG1000-B 六自由度工业机械臂](assets/LTG1000-B-6.png)

## 硬件与平台

| 项目 | 内容 |
|---|---|
| 机械臂 | LTG1000-B，6 轴，固定底座——无移动底盘、无导航 |
| 控制器 | HDU / CASS 控制柜（CODESYS），`AA55` TCP；默认 `192.168.0.104:2000`（`config/workcell.yaml` → `tcp`） |
| 末端执行器 | 无——本机没有夹爪 |
| 传感器 | 本栈无传感器——无相机、无激光雷达 |
| 运动学 | 正解与逆解都在 PLC 内；关节限位由 PLC 判定 |
| 平台 | Python 3；Robonix 系统服务（atlas、soma、vitals、executor、pilot、liaison）；**没有 ROS 2 图** |

## 软件包

| 软件包 | 来源 | 作用 |
|---|---|---|
| `hdu_cass_plc` | [`syswonder/primitive-hdu-cass-plc`](https://github.com/syswonder/primitive-hdu-cass-plc) —— 清单里的 `url:` | 唯一的原语：五条契约共享一个 PLC socket；`plc_sdk`（AA55 帧、CRC、SEQ、连接池）在包内 |
| 本体 | [`soma.yaml`](soma.yaml) + [`urdf/ltg1000_b_6.urdf`](urdf/ltg1000_b_6.urdf) | Soma 本体描述；URDF 是占位模型，不是实测模型 |

已提交的清单用 `url:` + `branch: main` 解析原语；`rbnx build` 会把它克隆到
`rbnx-boot/cache/primitive-hdu-cass-plc/`（同一仓库的所有实例共用），再运行它的
`scripts/build.sh`。两个脚本都优先使用被 gitignore 的 `robonix_manifest.local.yaml`（若存在）；
本仓库不需要它。

清单同时启动系统服务：atlas `127.0.0.1:50051`、soma `127.0.0.1:50091`（读 `soma.yaml`）、
vitals `127.0.0.1:50093`、executor `127.0.0.1:50061`、pilot `127.0.0.1:50071`、liaison
`127.0.0.1:50081`。

## 契约

五条都是 `mode: rpc` —— MCP 是**传输**而不是模式，所以 `.toml` 文件与传输无关。

| 契约 | gRPC | MCP | 请求 | 应答附加字段 |
|---|:---:|:---:|---|---|
| `get_state` | ✅ | ✅ | `coord_system` | `position[]`、`busy`、`valid`、`powered`、`homed` |
| `move` | ✅ | ✅ | `coord_system`、`position`（ACS：`dof` 个；MCS：3 或 6 个） | `elapsed_s`、`limit_detail` |
| `home` | ✅ | ✅ | — | `busy`、`elapsed_s` |
| `power_on` | — | ✅ | — | — |
| `power_off` | — | ✅ | — | — |

应答共有字段为 `transport_ok` / `transport_error` / `plc_status` / `plc_err`；只要
`transport_ok` 为 false，`plc_status` 就是 `-1`。每个请求还带可选的 `target_host` /
`target_port`——留空时用 `workcell.yaml` 里的 `tcp` 目标。

- **`coord_system=0`（ACS）**——六个关节角，单位**度**，顺序等于 `joint_names` 与 PLC 的轴序。
  不要按机械结构直觉重排。
- **`coord_system=1`（MCS）**——x,y,z 单位 **mm**，加 rx,ry,rz 单位**度**，基座系，欧拉 XYZ
  （`R = Rz·Ry·Rx`）。
- **`position` 是变长的**——ACS 必须正好 6 个。MCS 接受 3 个（只给平移；姿态**按 0 补齐**）
  或 6 个（平移 + 姿态）。其它长度一律回 `transport_error=7`，不发帧。
- **不做单位换算**——单位填错不会报错，只是会走到别的地方。
- **`move` / `home` 阻塞到 ACK**——PLC 在动作完成后才应答，所以返回即表示轴组已到位。
- **`power_on` 不是瞬时返回**——它要等 PLC 内部的 `powerDone`（最长 20 s；`power_timeout_s:
  25.0`）。抱闸在这里松开，所以垂直轴可能下沉。
- **`get_state` 是只读的**，任何时刻都可调用。`power_on` 之前回 `plc_status=4` 是设备在说
  「未使能」；链路是好的。
- **`powered` / `homed` 是推断值**，由本进程的命令历史推算，不是 PLC 上报的状态。重启、
  断链、或 PLC 回 `status=4` 时会归零。
- **没有 `stop`、没有速度字段、没有推送的关节状态流**——协议里都没有。急停必须走独立硬回路。

## 模型入口（Pilot → Executor → MCP）

Robonix 通过 **pilot（VLM）→ RTDL → executor → MCP** 访问模型，而不是外部 MCP 客户端。
pilot 的目录只列出 MCP 传输的能力，MCP 工具名是契约 ID 的末段（`get_state`、`move`、`home`、
`power_on`、`power_off`）——由框架推出，不可配置。因为 `power_on` / `power_off` 只有 MCP，
gRPC 客户端找不到这两条的提供方。

本部署不带任务级技能：上面五个工具就是模型可见的全部接口。也**没有确认环节**——模型发出
动作节点就会被执行。软件侧的保护只有原语里的逐命令校验加一个较窄的 `workspace` 盒子；
急停必须硬件接线。

`system.pilot` 已在清单里；它的三个 VLM 字段从 boot 进程的环境变量展开：

```yaml
system:
  pilot:
    listen: 127.0.0.1:50071
    log: info
    vlm:
      upstream: ${VLM_BASE_URL}
      api_key: ${VLM_API_KEY}
      model: ${VLM_MODEL}
      api_format: openai
```

`vlm` 要保留为块映射——写成 `vlm: {upstream: ${...}, ...}` 会让 YAML 把 `${...}` 里的 `{`
当成嵌套映射解析，boot 读不了清单。

```bash
cp .vlmkey.example .vlmkey
chmod 600 .vlmkey                 # 然后填上三个值

bash scripts/start.sh             # source .vlmkey，然后 rbnx boot
rbnx caps                         # hdu_cass_plc [ACTIVE], pilot [ACTIVE]
rbnx tools                        # 五个 MCP 工具
rbnx ask "..."                    # 或 rbnx chat
```

三个变量都必填。裸 `rbnx boot` 不会 source `.vlmkey`，需要先在当前 shell 里 export；少一个
会让整个栈失败（`missing required pilot config`），而不是起一个半死的 pilot。

## 安全闸与错误码

本原语**没有 `motion_enabled` 总开关**：INIT 成功后所有契约都可用。真正保护机器的是每条命令
发帧前的校验：

- **工作空间框**——`move` 把超出 `workcell.yaml`（`workspace`）笛卡尔框的 **MCS** 目标拒掉，
  回 `transport_error=12`、`plc_status=-1`、`elapsed_s=0`，越限的轴写进 `limit_detail`。
  ACS 目标原样透传，由 PLC 自己的关节限位判定：本层不做运动学，不保留第二份可能与真机漂移
  的 DH 参数。3 个分量的 MCS 目标只检查调用方真正指定的那三个轴。
- **全零目标**——默认拒绝全零目标（`reject_zero_target`）；agent 构造的空请求天然全零，
  放行等于让臂冲回零位。要回零请用 `home`。
- **白名单**——不在 `tcp.allowed_hosts` 里的目标在发 SYN 前就被拒（`transport_error=6`）。
  只做精确匹配，不支持 CIDR；`[]` / `null` 表示不限，必须显式写出。
- **参数检查**——`coord_system` 不对、`position` 长度不对、NaN、以及 `supports_mcs: false`
  都回 `transport_error=7`，不发帧。
- **就绪状态**——`powered` / `homed` 是推断值；判断用 `valid` + `plc_status`，不要只看
  `powered`。

`transport_error`——链路这一侧的码：

| 码 | 含义 | 该查哪里 |
|---|---|---|
| 0 | 无 | — |
| 1 | 建连失败 / 通道已失效 | 臂断电、IP/端口、白名单、PLC 需断电复位 |
| 2 | 发送失败 | 连接被对端关闭 |
| 3 | 等 ACK 超时 | 动作时间超过估算值，或 PLC 卡住 |
| 4 | 应答格式错 | 固件 / 协议版本不一致 |
| 5 | 排队超时（忙） | 同一台臂上并发命令太多 |
| 6 | 目标不在白名单 | `workcell.yaml` → `tcp.allowed_hosts` |
| 7 | 参数非法（**未发帧**） | 长度、坐标系、NaN、全零目标 |
| 11 | 原语未初始化 | `on_init` 失败 |
| 12 | **超出工作空间**（**未发帧**） | `workcell.yaml` → `workspace`；细节看 `limit_detail` |

8 / 9 / 10 已退役（原 gRPC 上游提供方用）；值不复用，免得旧日志被误读。

`plc_status`——PLC 自己的回答：

| 码 | 含义 | 触发条件 |
|---|---|---|
| 0 | OK | 命令完成 |
| 1 | 参数非法 | `LEN<2`、`TYPE/SYSTEM > 1`、`TYPE` 与固件 `CoordType` 不符 |
| 2 | 运动出错 | `plc_err` 是运动块的 `ErrorID` |
| 3 | 未知命令 | `CASE` 落到 `ELSE` |
| 4 | 未使能 / 未就绪 | `NOT powerDone` 或 `NOT RAP_Valid`；`READ_POS` 也回 4 |
| 5 | PLC 内部等超时 | 上电等 20 s、运动等 120 s |

`transport_ok=false` 时 `plc_status` 恒为 `-1`（PLC 根本没说话）。所以 `plc_status=2` 表示
「链路好、设备拒绝」；`plc_status=4` 通常只是「还没上电」。现场在 `plc_status=2` 下观测到过
`plc_err` 38（超限）、10（不可达）和 151（固件忽略）；其它值只有随使用逐渐积累。

## 工位与清单配置

现场事实放在一个文件里，`config/workcell.yaml`：**跟谁说话、允许谁驱动**（`tcp`）和
**可以走到哪**（`workspace`）。它**不入库**（含现场私有地址，已在 `.gitignore` 里）；从模板
[`config/workcell.example.yaml`](config/workcell.example.yaml) 复制：

```bash
cp config/workcell.example.yaml config/workcell.yaml
# 然后按现场收窄 tcp.allowed_hosts 与 workspace
```

```yaml
tcp:
  host: 192.168.0.104
  port: 2000
  allowed_hosts: [192.168.0.104]

workspace:
  enabled: true
  x: [-1270.0, 1270.0]      # mm，基座系
  y: [-1270.0, 1270.0]
  z: [-200.0, 1270.0]       # 工作面以下就撞
  rx: null                  # null = 不限
  ry: null
  rz: null
```

- **`tcp`**——默认目标与白名单。`target_host` / `target_port` 留空的请求打到这里。白名单精确
  匹配（IP 或主机名），不支持网段；默认目标会自动并入白名单。缺 `host` / `port` /
  `allowed_hosts` 会让 INIT 失败——绝不退化成「随便哪台机器」或「谁都能驱动」。
- **`workspace`**——基座系里的笛卡尔框，闭区间（`min <= v <= max`）。**只判 MCS 目标**，在
  发帧前判；ACS 目标交给 PLC 的关节限位。模板里的 x/y 是可达包络，不是工位：现场要收窄。
  `z=-200` 是工作面以下的下限——不要为了跑通测试把它调低。
- **解析器**——刻意做得很小的 YAML 子集（小节 + 缩进键；文件本身仍是合法 YAML）。未知小节 /
  键、重复键、缺必填键、类型错、区间写反都会让 INIT 失败并报出行号。文件缺失或读不了也让
  INIT 失败。`workspace.enabled: false` 允许但会打 warning：`move` 就不再拦截任何 MCS 目标。
- **INIT 时只读一次**——改完要重启栈。
- **路径解析**——绝对路径 → 部署根（从包根向上找第一个含 `robonix_manifest*.yaml` 的目录）→
  `$RBNX_INVOCATION_CWD`（实测是包目录，单靠它不可靠）→ 当前目录 → 包根。部署根那一级是
  `path:` 与缓存（`url:`）包的正常路径。

清单 `config:` 键（详见 [config.spec](https://github.com/syswonder/primitive-hdu-cass-plc/blob/main/config.spec)）：

| 键 | 默认值 | 含义 |
|---|---|---|
| `dof` | **必填** | 关节数（1..6）；决定 ACS 长度与 `get_state` 输出个数；关节名 `J1..J<dof>` 自动生成 |
| `supports_mcs` | `true` | `false` 时 MCS 请求回 `transport_error=7` |
| `reject_zero_target` | `true` | 拒绝全零 `move` 目标 |
| `workcell_file` | `config/workcell.yaml` | 现场事实文件的位置 |
| 传输调参 | 见 spec | 超时、队列深度、冷却、速度估算 |

已知表之外的传输键会让 INIT 失败。清单里的 `allowed_hosts` / `default_port` 会被忽略并打
warning——白名单和端口只在 `workcell.yaml` 里定义。

## 急停、断连与恢复

- **AA55 里没有 STOP 命令**，也没有软件中止。`power_off` 是伺服失能，不是急停：失能的
  垂直轴会下坠。真正的急停必须是独立硬回路。
- **单会话**——PLC 一次只服务一个连接。发往同一 `host:port` 的请求在进程内排队串行；
  等不到锁（超过 `queue_timeout_s`）的调用方回 `transport_error=5`。
- **通道失效后不自动重连**——如果帧已经发出、通道随后失效（`transport_error` 1–4），
  该目标被标记为 *poisoned*（中毒）；后续请求快速失败，回 `transport_error=1`。恢复方法是
  给 PLC 断电重启并重启服务。只是*建连*失败则只开始 `connect_backoff_s`（5 s）冷却。
  刚建好的连接 PING 不应答时，会在 `reconnect_grace_s`（8 s）后重试一次。
- **关栈是一次握手**——`0x0A` → ACK → 等 PLC 的 FIN。裸关 socket（`kill -9`、拔网线、
  客户端崩溃）会让 PLC 卡在旧会话上：TCP 连得上，但帧永远不应答，只能断电复位。要正常关闭
  栈（`Ctrl-C` / `rbnx shutdown`）；正常关闭后等约 8 s 再重连，因为 PLC 需要这段时间回到
  `Accept` 状态。
- **关栈也会让伺服失能**（原语配置里的 `shutdown_power_off: true`，默认开）。本进程实际
  连着链的每个目标在关会话前各发一次 `POWER_OFF`，这样停栈之后不会留下一台使能着的臂。
  它不给没连过的目标发帧，也不给已中毒的通道发——那些只会卡在握手超时上。这**不是**急停，
  也不会中止在途运动；失能后的垂直轴可能下沉，和手动 `power_off` 一样。每个目标最长等
  `power_timeout_s`（25 s）；失败只记日志，关闭流程照常走完。只有现场要求「停栈不改变
  使能状态」时才设 `false`。
- **空闲超时保持 0**——每次断开都要握手，而 PLC 是单会话，所以连接在进程整个生命周期内
  保持常驻。
- **急停复位之后**——先在柜子/示教器上清故障，boot 后只读，调 `get_state`：`plc_status=4`
  表示「未使能」且链路正常。然后按 PLC 要求的顺序走：`power_on`（MCP）→ `home` → `move`。
  只读检查通过前不要发运动命令。

INIT 本身不建连——它只解析 `workcell.yaml` 并建连接池。控制柜还关着的时候 boot，代价只是
一次失败的请求（外加冷却），不是 INIT 失败。

## URDF

`urdf/ltg1000_b_6.urdf` 是**占位模型**，不是实测模型：它的 link/joint 链、DH 参数、质量和
限位是从 PLC 侧常量和少量试探点重建的，不是来自厂商 CAD 或标定。它给 Soma 用（`soma.yaml`
里的 `urdf.path`）；只要求可读，并能在 RViz 里显示出一条看起来合理的六轴链。

运行期运动路径完全不读它：`get_state` / `move` 走 ACS/MCS，正解和逆解都在 PLC 里。
在真正的 URDF 到位之前，不要用这个文件做碰撞检查、TF 查询或抓取规划。换掉它时，要重新核对
`soma.yaml` 里的 `components[].urdf_link` / `urdf_joint`——Soma 不做交叉校验，名字过期只会在
之后表现为某个 TF 帧缺失。

## 前置条件

- **Robonix 工具链**——`rbnx` 在 `PATH` 上，按 Robonix 的安装说明安装（克隆
  `syswonder/robonix` 后 `make install`，再 `rbnx setup <robonix 源码目录>`）。
- **Python 3 + venv**——`scripts/build.sh` 会创建 `.venv`（`--system-site-packages`）并固定
  `grpcio`、`protobuf`、`grpcio-tools`、`mcp`、`fastmcp`、`pyyaml`。Debian/Ubuntu 上需要装
  `python3-venv`。
- **Pilot VLM key**——`cp .vlmkey.example .vlmkey && chmod 600 .vlmkey`，然后填
  `VLM_BASE_URL`、`VLM_API_KEY`、`VLM_MODEL`。`scripts/start.sh` 会 source 这个文件；
  裸 boot 需要先 export。
- **网络**——到控制柜的路由，以及它的地址写进 `config/workcell.yaml` → `tcp.allowed_hosts`。
- 不需要安装 ROS 2。

## 构建

```bash
bash scripts/build.sh
```

`build.sh` 是标准入口。它准备部署 venv，把 `RBNX_CODEGEN_PYTHON` 和 `PATH` 指向它，然后构建
清单里声明的每个软件包（`--no-update-check` 跳过构建前的更新检查——首次构建时如果原语
还没在 `rbnx-boot/cache/` 里，会克隆过去）。原语的 `scripts/build.sh` 运行：

```bash
rbnx codegen -p "$PKG" --mcp
```

然后对 `hdu_cass_plc/`（含 `plc_sdk`）做一次只查语法的 AST 检查。`--mcp` **必须带**：
处理函数的入参/返回值注解用到了生成的 `hdu_cass_plc_mcp` 模块，所以不带它的构建会在
import 期就失败，而不是等到第一次 MCP 调用。

只重建原语（首次构建后它就在原语仓库的缓存 checkout 里；或者克隆 `primitive-hdu-cass-plc`
并在那里跑 `rbnx build -p`）：

```bash
rbnx build -p rbnx-boot/cache/primitive-hdu-cass-plc
```

首次 boot 之前先跑一次构建——`rbnx boot` 的内联构建兜底不会用同样的方式设置
`RBNX_CODEGEN_PYTHON`。

## 启动

```bash
# 标准入口：source .vlmkey，把 .venv/bin 放最前，然后 boot
#（总是带 --no-update-check，跳过 boot 前的拉取）
bash scripts/start.sh

# 裸入口——先 export 三个 VLM 变量，再把 .venv/bin 放到 PATH 最前
export VLM_BASE_URL=... VLM_API_KEY=... VLM_MODEL=...
export PATH="$PWD/.venv/bin:$PATH"
rbnx boot -f ./robonix_manifest.yaml
```

`.venv/bin` 在运行期也重要，不只是构建期：加载原语时 `robonix-api` 会 import
`mcp` / `fastmcp`，它们装在 venv 里。`scripts/start.sh` 会设置 PATH；裸 `rbnx boot` 不会。

启动后：

```bash
rbnx caps     # hdu_cass_plc [ACTIVE], pilot [ACTIVE]
rbnx tools    # get_state / move / home / power_on / power_off
```

没有 `motion_enabled` 开关可拨。boot 后先做只读：调 `get_state` 并检查 `plc_status`，确认
无误再发任何运动；「先只读」是流程要求，不是总开关强制执行的。

## 验收记录

| 阶段 | 命令 | 预期 |
|---|---|---|
| 静态 | `bash scripts/build.sh` | codegen（proto + MCP）和 AST 检查通过；不访问网络 |
| 单元 | `python3 -m unittest discover -s tests -t tests`（在原语仓库） | 所有测试通过；不连 PLC、不需要运行时 |
| 启动 | `bash scripts/start.sh`，然后 `rbnx caps` | 系统服务起来；`hdu_cass_plc` 和 `pilot` ACTIVE |
| 只读 | `power_on` 之前用 MCP `get_state`，`coord_system=0` | `transport_ok=true`；已使能则 `plc_status=0`，未使能则 `4`（链路仍正常） |
| 上电 | MCP `power_on` | 等 PLC 的 `powerDone`（最长 20 s）后才 ACK；抱闸松开可能让垂直轴下沉 |
| 回零 | 走 MCP 或 gRPC 的 `home` | 原生 HOME（0x03）；PLC 完成后返回；位姿由 PLC 定义 |
| 运动（ACS） | `move`，`coord_system=0`，六个关节角 | 到位；关节限位由 PLC 判（越限回 `plc_status=2`） |
| 运动（MCS） | `move`，`coord_system=1`，框内三个值 | 姿态按 0 补齐；臂到位 |
| 拒绝（工作空间） | `z=-200` 以下的 MCS 目标 | `transport_error=12`、`plc_status=-1`、`elapsed_s=0`，`limit_detail` 指出越限轴，臂不动 |
| 拒绝（参数） | 5 元素 position / NaN / 全零 / 主机不在白名单 | `transport_error` 7 / 7 / 7 / 6，不发帧 |
| 关栈 | `Ctrl-C` / 正常停止 | （会话正常时）`POWER_OFF` → `0x0A` → ACK → FIN；约 8 s 后 PLC 重新接受连接 |
| 脏断开 | `kill -9` 或拔网线 | PLC 卡在旧会话上；需要断电重启再重启服务 |

验收后在这里填上机器人版本、Robonix commit（`git -C <robonix> rev-parse HEAD`）和实测值。

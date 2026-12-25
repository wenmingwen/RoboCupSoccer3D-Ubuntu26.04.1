---
title: utaustinvilla3d AI 代码修改上下文
version: v3.7-summary
source: utaustinvilla3d总结.txt
verified_files: 150
status: 信息汇总完成，未修改任何代码
language: C++17
build: CMake
binary: agentspark
server: SimSpark / rcssserver3d
team_size: 11
---

# utaustinvilla3d AI 代码修改上下文

> 本文档是**代码修改专用上下文**，不是修改指令。  
> 修改代码前必须遵守 §12 硬性规则；定位文件用 §13 任务路由表。

---

## 0. AI 使用协议

| 项 | 约定 |
|---|---|
| 角色 | 依据本文档理解项目，再按用户指令做**最小侵入**修改 |
| 禁止 | 不主动改代码；不手改 `ikfast` 生成代码；不混用两套 math/memory |
| 必读 | §5 坐标/单位约定、§6 关节映射、§11 坑位清单、§12 硬性规则 |
| 修改后 | 新增 `.cc` 必须加入 CMake `SRCS`/`CORE_FILES` |
| 核实状态 | CMake 编译单元已全部核实；剩余仅脚本/生成代码/元数据 |

---

## 1. 项目概览

- **定位**：UT Austin Villa RoboCup 3D 仿真联赛基础代码发布版。
- **形态**：每球员一个独立 `agentspark` 进程，TCP 连 `rcssserver3d`。
- **机型**：11 个异构 Nao（`NUM_AGENTS=11`），另支持 Gazebo。
- **维护**：Patrick MacAlpine / Peter Stone（UT Austin）。

### 包含
双倒立摆全向步行引擎、技能描述语言、全机型起身、两种基础踢球（其一用 IK）、
演示带球/射门、粒子滤波自定位、球/对手卡尔曼跟踪、消息解析、RoboViz 绘图、
drop-in 通信、踢球/直走优化示例、简单足球示例、fat proxy、Gazebo、统计脚本。

### 不包含
长踢/守门员扑救等完整技能集、最快步行优化参数、完整高层策略（阵型与角色分配）。

---

## 2. 构建与运行

```bash
cmake .          # 找不到 RCSSNET3D 时设 SPARK_DIR 后重跑
make
./start.sh <host>                 # 全队 11 人
./start_simple_soccer.sh <host>   # 简单足球示例
./start_gazebo.sh <host>          # Gazebo
./start_penalty_kicker.sh <host>  # 点球射手
./start_penalty_goalie.sh <host>  # 点球守门员
./start_fat_proxy.sh <host> -p <proxy_port>
./kill.sh                         # killall -9 agentspark
./agentspark --help
```

### CMake 关键点（本地唯一改动）
- `CMAKE_CXX_STANDARD 17`
- `BOOST_BIND_GLOBAL_PLACEHOLDERS`
- `-Wno-dangling-pointer`
- `copy_libs.sh` 的 `POST_BUILD` **已注释禁用** → 需手动跑脚本
- include 目录含 `utwalk/`（内部用 `<memory/Memory.h>` 等尖括号包含）

### FindRcssnet3d.cmake
| 项 | 值 |
|---|---|
| 搜索路径 | `SPARK_DIR` 环境变量优先，其后 Windows 默认路径 |
| 头文件标志 | `rcssnet/addr.hpp` |
| 库名 | `rcssnet3D` / `rcssnet3D_debug`（**大写 D**） |
| 后缀 | `simspark` / `include/simspark` / `lib/simspark` |

### 跨机部署
- `libs/` 加入 `LD_LIBRARY_PATH`
- `scripts/copy_libs.sh` 自动拷共享库
- `scripts/copy_files_needed_to_run.sh <dest>` 拷"可执行+库+脚本+参数+技能"
- ⚠️ **Ubuntu 14.04 默认 libc 与 16.04 不兼容** → 不能盲目拷系统库
- ⚠️ 必须保留 `skills/` 与 `paramfiles/` 相对目录结构

---

## 3. 单周期数据流

```text
GetMessage()
  └─ Think(msg)
       ├─ parser->parse()            # 写 raw_sensors_/raw_joint_angles_（弧度）
       ├─ bodyModel->refresh()
       ├─ processVision()/processSightings()
       │    ├─ particleFilter->processFrame()
       │    ├─ updateMatricesAndMovingObjs()
       │    ├─ ballKalmanFilter->processFrame()
       │    └─ opponentKalmanFilters->processFrame()
       ├─ updateFitness()            # ★早于 act()，me/ball 滞后一周期
       ├─ calculateAngles()          # ★后被 InertialFilter 覆盖
       ├─ preProcessJoints()         # spark_joint_signs
       ├─ postProcessJoints()        # ★上周期命令转 raw
       └─ act()
            ├─ refresh()             # ★此处才更新 me/ball
            ├─ checkingFall() / resetForKickoff / selectSkill()
            ├─ core->move() → MotionCore.processMotionFrame()
            │    ├─ SensorModule.processSensors()   # ★覆盖 angleX/Y
            │    ├─ KinematicsModule.calculatePose()
            │    └─ UTWalkEngine.processFrame()
            └─ composeAction()       # PID 速度指令 + say + fatproxy
  └─ PutMessage(action + "(syn)")
```

### 两处一周期延迟（源码原样）
1. `postProcessJoints()` 在 `act()` 之前 → `composeAction` 用**上周期**引擎命令
2. `updateFitness()` 在 `act()/refresh()` 之前 → `me`/`ball` 是**上周期**值

---

## 4. 文件地图

| 模块 | 关键文件 | 职责 |
|---|---|---|
| 入口 | `main.cc` | 选项解析/TCP/主循环/行为类分发 |
| 行为 | `behaviors/naobehavior.cc/h` | Think/act/行走/避障/技能调度 |
| 策略 | `behaviors/strategy.cc` | `selectSkill()`/`beam()`/demo |
| 踢球 | `behaviors/kicking.cc` | 选脚/站位/接近/执行 |
| 起身 | `behaviors/checkfall.cc` | 跌倒检测+起身状态机 |
| 示例队 | `behaviors/simplesoccer.cc/h` | 阵型+贪心角色分配 |
| 点球 | `behaviors/pkbehaviors.cc/h` | 占位 STAND |
| Gazebo | `behaviors/gazebobehavior.cc/h` | 恒 `goToTarget(ball)` |
| 感知 | `parser/parser.cc/h` | S 表达式解析 |
| 世界模型 | `worldmodel/worldmodel.cc/h` | 坐标矩阵/对象/比赛状态 |
| 自定位 | `particlefilter/PFLocalization.cc/h` | 500 粒子 PF |
| 球跟踪 | `kalman/BallKF.cpp/h` | 7 状态 EKF（相对系） |
| 对手跟踪 | `kalman/PlayerKF.cpp/h` | 11 模型 EKF |
| 身体模型 | `bodymodel/bodymodel.cc/h` | 限位/FK/IK/稳定化/PID |
| 执行 | `servercomm/primitives.cc` | `composeAction()` |
| 技能 | `skills/skill.cc/h`、`skillparser.h`、`curve3d.cc/h`、`*.skl` | 技能框架/解析/曲线 |
| 步行 | `utwalk/**` | 双倒立摆步行引擎 |
| 技能 IK | `ikfast/ikfast.cpp/h` | OpenRAVE 生成包装（勿改） |
| 通信 | `audio/audio.cc/h` | 73 位时分复用 say |
| 绘图 | `rvdraw/rvdraw.cc/h` | UDP 32769 RoboViz |
| 优化 | `optimization/optimizationbehaviors.cc/h` | FixedKick / WalkForward |
| 统计 | `stats/recordstatsbehavior.cc/h` | 半场统计 |
| 参数 | `paramfiles/defaultParams*.txt` | 公共 + t0~t4 + gazebo |

---

## 5. 坐标 / 单位 / 运算符约定（★最高优先级）

### 5.1 旋转正角方向
| 阵营 | 函数 |
|---|---|
| **CW（顺时针）** | `VecPosition::rotateAboutX/Y/Z`、`HCTMatrix::createRotateX/Y/Z`、`Vector2::rotateRight()` |
| **CCW（逆时针）** | 其余全部：`HCTMatrix::createRotateGeneral`、`SIM::Point2D::rotate`、utwalk `RotationMatrix/Pose3D/Pose2D/Vector2.rotate/rotateLeft`、`getWalk rotation` |

> ⚠️ 行为层 `rotateAboutZ`（CW）与 `getWalk rotation`（CCW）**相反**。

### 5.2 `operator*` 语义
| 类型 | 语义 |
|---|---|
| `VecPosition * VecPosition` | 逐分量乘（点积用 `dotProduct()`） |
| `SIM::Point2D * Point2D` / utwalk `Point2D` | 逐分量乘 |
| utwalk `Vector2/Vector3/Vector<n>` | **点积，返标量** |
| `Vector3 ^ Vector3` | 叉积 |
| `Pose3D * Vector3` / `Pose2D * Vector2` | 变换点 |
| `Matrix3x3 * Vector3` 等 | 矩阵×向量 |
| `NMatrix * NMatrix` | 矩阵乘（**维度不符静默返零**） |

### 5.3 矩阵求逆失败行为
| 实现 | det≈0 时 |
|---|---|
| `HCTMatrix::getInverse()` | **返回单位阵** |
| `Matrix3x3/Matrix2x2::invert()` | **返回天文数字**（`numeric_limits::min≈1.18e-38`） |
| `RotationMatrix::invert()` | `transpose()`（正交安全） |
| `NMatrix Invert22()` | 无守卫 → inf |
| `Matrix<m,n>::invert()` | **只声明未定义** → 链接错误 |

### 5.4 机体系 vs Geometry
- 机体系：**前=+X，左=+Y**
- 两套 `Point2D`：`isInFrontOf=+Y`、`isLeftOf=-X`（**与机体系相反**，注释错误）
- `Rectangle::isInside` 按 x/y 轴判界，正确

### 5.5 单位链
```text
服务器关节角(度)
  → parser 写 bodyModel(度) + JointBlock(弧度)
  → preProcessJoints 符号翻转(弧度)
  → 步行引擎(弧度)
  → postProcessJoints(弧度)
  → composeAction RAD_T_DEG 转度
  → setTargetAngle(度) → PID 速度
```
- `ikfast`：`eetrans` 米、`eerot` **行主序** 3×3、解为**弧度**（可能越界）
- `MassCalibration`：**克/mm**；`bodymodel Component`：**千克**（两套不一致）

### 5.6 两套 Geometry 硬冲突
| 项 | 外层 `math/Geometry` | `utwalk/math/Geometry` |
|---|---|---|
| 命名空间 | `SIM` | **全局** |
| 标量 | `double` | `float` |
| `EPSILON` | `SIM::EPSILON` | **全局 const double**（与 headers.h 冲突） |
| `CoordSystemT` | 用 vecposition.h 全局 enum | **自定义全局 enum**（硬冲突） |
| 宏 | 带括号 | **无括号 + 无 #ifndef** |
| `Line2D` | 有 start/end/段方法 | **无段方法** |
| `using namespace std` | 仅 .cc | **在 .h 中** |

> ⚠️ **严禁**向含 `headers.h`/`vecposition.h` 的文件加 `#include <math/Geometry.h>`。  
> ⚠️ utwalk 宏无括号：`1/TWOPI` = `1/M_PI*2` = 2/π（错）。

---

## 6. 关节权威映射

| 代号 | 服务器名 | utwalk Joint | 含义 | EFF_* |
|---|---|---|---|---|
| H1/H2 | hj1/hj2 | HeadYaw/HeadPitch | 头 | EFF_H1/H2 |
| A1~A4 | laj1-4/raj1-4 | L/RShoulderPitch/Roll, ElbowYaw/Roll | 臂 | EFF_LA*/RA* |
| L1 | llj1/rlj1 | L/RHipYawPitch | 髋耦合 | EFF_LL1/RL1 |
| L2 | llj2/rlj2 | L/RHipRoll | 髋滚 | EFF_LL2/RL2 |
| **L3** | llj3/rlj3 | L/RHipPitch | **髋俯仰（非膝!）** | EFF_LL3/RL3 |
| **L4** | llj4/rlj4 | L/RKneePitch | **膝** | EFF_LL4/RL4 |
| L5 | llj5/rlj5 | L/RAnklePitch | 踝俯仰 | EFF_LL5/RL5 |
| L6 | llj6/rlj6 | L/RAnkleRoll | 踝滚 | EFF_LL6/RL6 |
| L7 | llj7/rlj7 | L/RToePitch | 趾 | EFF_LL7/RL7 |

- **索引顺序**：`HJ_*/EFF_*` = 头→臂→腿(含趾)；utwalk `Joint` = 头→腿→臂→趾  
  → `i>=2` 时 `Joint(i)≠EFF_i`，必须经 `UTWalkJointToSimEffectors` 映射
- **限位**：bodymodel = raw 帧(度)；utwalk = processed 帧(弧度)，pitch 关节**符号相反**
- **标准微蹲**：L1=0, L2=±6, L3=18, L4=-30, L5=18, L6=∓6, L7=0

---

## 7. 行为层要点

### 7.1 act() 优先级
1. `checkingFall()` → resetSkills + setUseOmniWalk(false) + return
2. `resetForKickoff`（BEFORE_KICK_OFF/GOAL_*）→ STAND + `core->move(0,0,0)`
3. 正常：仅当 `skills[skill]->done()` 或 `useOmniWalk()` 才重新 `selectSkill()`

### 7.2 行走链
- `getWalk(paramSet, direction, rotation, speed)`：切线法分解，返 `SKILL_WALK_OMNI`
- `goToTargetRelative(targetLoc, targetRot, ...)`：**targetLoc 必须是局部系**（全局目标先 `g2l()`）
- `goToTarget(target)`：距目标<1m → turnAngle=0
- `getMaxXSpeed/getMaxYSpeed` 返回**最大步长 mm**，非 m/s

### 7.3 踢球
- `kickBall(kickType, target)` → 距球>1 走向偏移点，否则 `kickBallAtPresetTarget()`
- 选脚：`computeKickCost` 最小；**目标锁 5s**、**选脚迟滞 0.5s**
- 执行三条件：球可见 + 包围盒内 + 球速≤0.1（fatproxy 例外）
- 包围盒极小：top/bottom 0.01、left/right 0.01（IK 0.025）、角度 2°
- `MPS_SCALE=43.674733875`（PF 速度估计→m/s）

### 7.4 起身
- 检测：`accelX<-6.5`(up) / `>7.5`(down，复检 6.5) / `accelY±6.5`(left/right)
- 前倒序列 3→10；后倒序列 3→16
- 起身直写 `setTargetAngle`，**不经 spark_joint_signs** → 脚趾正常
- 状态 9 用 `stateDown10MinTime`（命名错位）；gyro 门控只查正向>0.5

### 7.5 子类
| 类 | beam | selectSkill |
|---|---|---|
| NaoBehavior | `-15+uNum, 0, 0` | `demoKickingCircle()` |
| SimpleSoccer | 按角色 | ON_BALL 距球>1 走球，否则踢向对方门 |
| PKShooter | -0.5,0,0 | STAND（占位） |
| PKGoalie | -14.5,0,0 | STAND（占位） |
| Gazebo | -14.5,0,0 | **恒 goToTarget(ball)**，从不踢球 |

---

## 8. 感知 / 世界模型 / 滤波

### 8.1 Parser
- 每周期先 **FRP 清零**
- `parseGyro/parseAccelerometer`：**sensor_block X/Y 交换**；accel 另做 K=0.9 低通+轴修正给 bodyModel
- `parseHingeJoint`：bodyModel(度) + JointBlock(弧度)
- `parseLine` 含 nan → return true（不废整条 see）
- `parseGameState` 调 `getRVSender()`（**可能 NULL**）

### 8.2 processVision
- 非真值时 `fixedPos.setZ(0.53 - cameraHeight)`（硬编码躯干高）
- `SIGHT_WINDOW_DEG=45`：看了没看到 → `validPosition=false`
- 对手跌倒：`head.z < 0.3`

### 8.3 PF
- 500 粒子；**对数域**观测更新（`getSim = -0.5*(dev/sigma)²`）
- 地标 8 个 + 11 条实际线；里程计表**仅注册 SKILL_WALK_OMNI**
- `setForBeam` 99% / `setForTeammateSighting` 75% 重播种
- `filterBall()` **空函数**（球 KF 在 parser 中调）

### 8.4 KF
- BallKF/PlayerKF 都是**机器人相对系**（机器人位姿钉 0）
- 恒用 `closeBall/closePlayerMeasurementUpdate`（相对 x/y）
- 输出 `vision.polar`(相对) + `absVel`(全局)
- PlayerKF 未见判定额外含 `haveSighting/validPosition`
- `OrigKalmanFilter::Reset()` **仅重置 P，不重置 X**

---

## 9. utwalk 步行引擎

### 9.1 调度
- `MotionCore.move()`：**站立冷却 0.5s**；`percentage_speed_=true`、`pedantic_walk_=false` 恒置
- `processMotionFrame`：`frame_id<=last_processed` 跳过；`//logMemory()` 被注释

### 9.2 三套参数
| 前缀 | 用途 |
|---|---|
| （无） | PARAMS_DEFAULT |
| `pos_` | PARAMS_POSITIONING（机型文件中与无前缀同值） |
| `app_` | PARAMS_APPROACH_BALL |

- `k_ = sqrtf(9806.65/walk_height_)`
- `com_measurement_delay_=0.02`、`foot_separation_=100`、`correction_fwd_=0` 固定
- PID **仅 P 从参数读**（I=D=0）
- `getParam` 缺键 **throw**（在 `new MotionModule` 时早期 terminate）

### 9.3 力矩系数（★关键）
```text
command_time_factor = (-0.7/990)*angle_time_ + (1 + 0.7/990*10)
  angle_time_ = 10   (walk())  → 1.0  （100% 力矩）
  angle_time_ = 1000 (stand()) → 0.3  （30% 力矩）
```
> 改 `angle_time_` 会**同时改变力矩幅度**，不只是命令时长语义。

### 9.4 IMU 角度数据流（★关键）
```text
calculateAngles() 写 raw angleX/Y（atan2）
  → SensorModule.processSensors() 拷贝 raw→processed
  → ★用 InertialFilter.getRoll()/getTilt() 覆盖 processed[angleX/angleY]
  → KinematicsModule/UTWalkEngine 用的是滤波角度
```
> 改步行角度来源须改 `SensorModule.cpp`/`InertialFilter.cpp`，**不是** `calculateAngles`。

### 9.5 InertialFilter
- 4 状态 KF × 2 轴（roll/tilt）
- **L 增益由 MATLAB dlqe 预计算硬编码**（50Hz/100Hz 两组）
- `dt=0.02` 硬编码；`gyro_scale=0.405`；`iu_height=0.35`
- **前 30 帧输出原始角度**，第 30 帧激活 KF

### 9.6 内存块（10 种，全部已核实）
| 块 | version | 初始化风险 |
|---|---|---|
| frame_info / vision_frame_info | 0 | **需 3 参无默认 ctor**；start_time=-1；log_block=true |
| raw_sensors / processed_sensors | 0 | **values_[19] 完全不初始化**（11 个永不写） |
| raw_joint_angles / processed_joint_angles | 0 | 清零，弧度 |
| raw_joint_commands / processed_joint_commands | 1 | **send_stiffness_ 未初始化**；angle_time_=1000 |
| body_model | 3 | 默认构造安全 |
| walk_request | 0 | **pedantic_walk_ 死字段** |
| walk_engine | 1 | **4 字段未初始化** |
| sim_effectors | 0 | 安全；**第三套 PID 存储**（utwalk Joint 序，无 ET） |
| graphable | 0 | **实际最多 99 条**；每帧 24 条 |
| odometry | 0 | **完全未使用**；kickVelocity/kickHeading 未初始化 |

### 9.7 内存框架
- `MemoryBlock` ctor **只设 log_block=false，不初始化 header**
- `PrivateMemory` dtor **delete 被注释** → 块永不释放（泄漏），**不会双重释放**
- `Memory::getBlockByName` 用 **C 风格强转**（无类型检查）
- `Module::requiresMemoryBlock` **存在性检查被注释** → 只是白名单登记
- `SharedMemory`/`Lock`/`Logger` **均未启用**

### 9.8 三套 PID
| 存储/控制器 | 索引序 | 单位 | scale | errorTolerance |
|---|---|---|---|---|
| bodymodel Effector | EFF_* | 度 | 有 | 有(2.0) |
| SimEffectorBlock | utwalk Joint | 度 | 有 | **无** |
| utwalk PIDController | — | 弧度/mm | 无 | 无 |

---

## 10. 技能系统

### 10.1 结构
`Macro`（7 种）→ `KeyFrame` → `Skill`

### 10.2 语法要点
- `STARTSKILL/ENDSKILL`、`STARTSTATE/ENDSTATE`、`REFLECTSKILL`
- macro 各 `confix_p(..., "end")`
- ⚠️ **`stabilize` 必须带 `end`**（README 缺 end，照抄会静默解析失败）
- ⚠️ README 把 `roll` 写成 `role`
- `VALUE` 支持完整算术表达式；`$param` 文本替换
- `REFLECTSKILL` 源技能须先定义

### 10.3 三个 .skl
| 文件 | 帧数 | 时长 |
|---|---|---|
| stand.skl | 1 | wait 0.04 |
| kick.skl | 17 | ≈3.84s |
| kick_ik_0.skl | 5 | ≈0.52s |

### 10.4 新增技能四件套（踢球类）
1. `.skl`
2. `headers.h` 枚举 + `headers.cc` 映射
3. `naobehavior.cc` `readSkillsFromFile`
4. `kicking.cc` 两 switch + 参数前缀组

---

## 11. 坑位清单（按严重度）

### P0 — 会导致崩溃/编译失败
| ID | 坑 |
|---|---|
| P0-1 | 两套 Geometry 三处硬冲突（EPSILON / CoordSystemT / 宏） |
| P0-2 | `Module` 未 requires 就 get → ptr 未初始化 → 崩溃 |
| P0-3 | `getParameter`/内联 find 无缺键检查 → 崩溃 |
| P0-4 | 步行参数缺键 → 早期 terminate |
| P0-5 | `MVTools` double 变体声明但无实现 → 链接错误 |
| P0-6 | `Matrix<m,n>::det/adjoint/invert` 只声明未定义 → 链接错误 |
| P0-7 | `readSkillsFromFile` 解析失败只打印，不抛 → 静默缺技能 → 空指针 |
| P0-8 | `REFLECTSKILL` 源不存在 → 空指针 |
| P0-9 | `getRVSender()` 可能 NULL，多处直接解引用 |

### P1 — 语义陷阱
| ID | 坑 |
|---|---|
| P1-1 | `spark_joint_signs[22/23]=0` → **步行脚趾不动**（踝存活；起身正常） |
| P1-2 | `calculateAngles` 输出被 InertialFilter 覆盖 |
| P1-3 | `updateFitness` 在 act 前 → me/ball 滞后一周期 |
| P1-4 | `postProcessJoints` 在 act 前 → 命令滞后一周期 |
| P1-5 | `command_time_factor` 由 angle_time_ 决定（10→1.0 / 1000→0.3） |
| P1-6 | `Range::operator</>` 是 **Allen 区间关系**，非数值比较 |
| P1-7 | `NMatrix` 维度不符**静默返零** |
| P1-8 | 两套 Point2D 前/左轴与机体系相反 |
| P1-9 | 两套 Point3D `operator*(标量)` BUG（第三分量 y*z） |
| P1-10 | `Matrix3x3/2x2::invert` 奇异返天文数字 |
| P1-11 | `RotationMatrix(axis)` 零角度除零 → NaN |
| P1-12 | `getAngleAxis()` Vector3 版 co<-1 误设 1 + π 除零 |
| P1-13 | `WalkRequestBlock::pedantic_walk_` 引擎完全不读 |
| P1-14 | `defaultParams_gazebo.txt` **零参数** → Gazebo P=0.2 来自代码 |
| P1-15 | `utwalk` 宏无括号 → `1/TWOPI`=2/π |
| P1-16 | `utwalk Line2D` 无段方法（PF 线匹配必须用 SIM 版） |

### P2 — 设计现状/未启用
| ID | 坑 |
|---|---|
| P2-1 | PrivateMemory 块永不释放（泄漏但不双删） |
| P2-2 | Logger 三重失效（/dev/null + logMemory 注释 + 仅 FrameInfo 开 log） |
| P2-3 | SharedMemory addBlock 缺 return + 对象切片 |
| P2-4 | Lock `notify_one()` 实际 `notify_all()` |
| P2-5 | OdometryBlock 完全未使用 |
| P2-6 | Matrix.h/Vector.h/RingBuffer.h/Matrix2x2 活跃路径未用 |
| P2-7 | SensorBlock 19 个全不初始化（11 个永不写） |
| P2-8 | GraphableBlock 实际 99 条上限 |
| P2-9 | RecordStats 本地累加分数（非服务器下发） |
| P2-10 | FixedKick 不启用真值定位但 fitness 用真值 |

---

## 12. 硬性规则（修改前必查）

### 构建
- [ ] 新增 `.cc` 加入 CMake `SRCS`/`CORE_FILES`
- [ ] **不改 ikfast 生成代码**
- [ ] 不向含 `headers.h`/`vecposition.h` 的文件加 `<math/Geometry.h>`

### 枚举/技能
- [ ] 改枚举同步 `headers.cc`
- [ ] 新技能名带 `LEFT_LEG`/`RIGHT_LEG`，踢球类带 `KICK`/`KICK_IK`
- [ ] `.skl` 中 `stabilize` **必须带 end**
- [ ] `REFLECTSKILL` 源先定义

### 坐标/单位
- [ ] 全局目标传 `goToTargetRelative` 前必须 `g2l()`
- [ ] 旋转方向查 §5.1
- [ ] `operator*` 语义查 §5.2
- [ ] 关节索引/限位/单位查 §6

### 参数
- [ ] 参数名值间 **TAB**（非空格）
- [ ] 加载顺序：`defaultParams` → `t<type>` → 自定义（后覆盖前）
- [ ] 新键必须写入会被加载的文件

### 内存/模块
- [ ] 新增块：先 `addBlockByName` → 再 `requiresMemoryBlock` → 再 `getMemoryBlock`
- [ ] 新块 ctor 必须设 `header.version/size`
- [ ] 不改 PrivateMemory 所有权（除非引入引用计数）

### 步行
- [ ] 改步态优先改参数文件，引擎本体慎改
- [ ] `calcShiftFrac` 与 `resetTime` 耦合，改一处须同步
- [ ] 改角度来源改 SensorModule/InertialFilter
- [ ] 改 IMU 滤波须用 dlqe 重算 L

### 协议
- [ ] 回复保留 `"(syn)"`
- [ ] 用队友/对手位置前查 `validPosition`
- [ ] `getRVSender()` 前判空

---

## 13. 任务路由表

| 任务 | 目标文件 |
|---|---|
| 高层策略 | `strategy.cc` `selectSkill()`/`beam()` |
| 阵型/角色 | `simplesoccer.cc` |
| 新技能 | `.skl` + `headers.h/cc` + `naobehavior.cc` |
| 踢球动作 | `kick.skl`/`kick_ik_0.skl` + 参数 |
| 踢球选脚/目标 | `kicking.cc` |
| 踢球站位/接近 | `kicking.cc` + `kick_gen_approach_*` |
| 带球 | `kicking.cc` + `drib_*` |
| 步态参数 | 机型 `utwalk_/pos_/app_` |
| 步态生成 | `UTWalkEngine.cpp`（慎改） |
| 站立迟滞 | `MotionCore.cpp` `move()` |
| 步行腿 IK | `InverseKinematics.cpp` |
| 步行 FK/CoM | `ForwardKinematics.cpp` |
| 机器人尺寸 | `RobotDimensions.h`（硬编码） |
| 质量 | `MassCalibration.h`（硬编码） |
| COM 误差窗口 | `UTWalkEngine.h` `RingBufferWithSum<Vector3,20>` |
| 步行内部 PID | `PIDController.cpp` / `WalkEngineParameters` |
| 关节 PID 增益 | `bodymodel.cc`（固定技能）/ `SimEffectorBlock.h`（步行） |
| 站立/行走力矩 | `UTWalkEngine` `angle_time_` |
| FK 倾角来源 | `SensorModule.cpp` / `InertialFilter.cpp` |
| IMU 滤波 | `InertialFilter.cpp`（L 须重算） |
| KF 矩阵/性能 | `NMatrix.cpp` |
| 内存块字段 | `utwalk/memory/*.h` |
| 调试图表 | `GraphableBlock.h` + `graph_->addData` |
| 启用日志 | `Logger.cpp` + 打开 `logMemory()` + `setBlockLogging` |
| 启用共享内存 | `SharedMemory` + `Memory(true,...)` |
| 关节符号 | `InterfaceInfo.h` |
| 起身 | `checkfall.cc` + `getup_*` |
| 关节限位 | `bodymodel.cc` / `RobotInfo.h` |
| 感知解析 | `parser.cc` |
| 自定位 | `PFLocalization.cc` |
| 球/对手跟踪 | `BallKF.cpp` / `PlayerKF.cpp` |
| 指令/say/fatproxy | `primitives.cc` |
| 通信 | `audio.cc` |
| 绘图 | `rvdraw.cc` |
| 点球 | `pkbehaviors.cc` |
| Gazebo | `gazebobehavior.cc` |
| 踢球优化 | `optimizationbehaviors.cc` FixedKick |
| 直走优化 | `optimizationbehaviors.cc` WalkForward |
| 比赛统计 | `recordstatsbehavior.cc` |
| 新行为类 | `behaviors/xxx` + `main.cc` + CMake + start 脚本 |

---

## 14. 优化任务

### 14.1 服务器端必改配置
| 文件 | 开关 |
|---|---|
| `<server>/share/rcssserver3d/rsg/agent/nao/naoneckhead.rsg` | `setSenseMyPos/setSenseMyOrien/setSenseBallPos = true` |
| `~/.simspark/spark.rb` | `$agentSyncMode = true` |
| `<server>/share/rcssserver3d/rcssserver3d.rb` | `$enableRealTimeMode = false` |
| `<server>/share/rcssserver3d/naosoccersim.rb` | `BeamNoiseXY = 0`, `BeamNoiseAngle = 0` |

### 14.2 运行
```bash
rm <output_file>
./sample_start-optimization.sh <agent_body_type> <parameter_file> <output_file>
cat <output_file>
```
- 任务切换：脚本开头 `task="kick"` 或 `"walk"`
- 脚本同时启动 server + agent，**检测到输出文件即杀两者**

### 14.3 两个任务
| 任务 | beam | 行为 | fitness |
|---|---|---|---|
| FixedKick | `kick_xoffset/yoffset/angle` | 固定左脚踢 ×10 | 球前向 X 距离均值 |
| WalkForward | -12,0,0 | 走向 (15,0,0)，10s×10 轮 | 平均前向 X 距离 |

- FixedKick **不启用**真值定位，但 fitness 用真值
- WalkForward **启用**真值定位，把球移到 (0,-9,0)

---

## 15. 统计任务

### 15.1 两套工作流
```bash
# A: 我队 vs 对手
start-game-me.sh <out> <opponent_dir> <left|right>
# B: 任意两队
start-game-2teams.sh <out> <team1_dir> <team2_dir> <left|right>
```
- A 由 `RecordStatsBehavior` 写；B 由 `gameMonitor.py` 监听 monitor 写
- 只统计**单个半场**
- 推荐先 `rm` 输出文件（`ios::app` 会累积）

### 15.2 异常判据
| 标记 | 含义 |
|---|---|
| missing | 从未被看到 |
| late | 开局不在，后出现 |
| crash | 曾出现，结束时不在 |

### 15.3 阈值
kickoff 35s / corner 20s / indirect 25s（定义在 `recordstatsbehavior.h`）

---

## 16. 参数文件速查

### 16.1 格式
- `key<TAB>value`，单换行分隔
- 注释：`//`、`/* */`、`#`
- 后加载覆盖前

### 16.2 机型映射
| type | unum | 脚趾 |
|---|---|---|
| t0 | 1,2 | 无 |
| t1 | 3,4 | 无 |
| t2 | 5,6 | 无 |
| t3 | 7,8 | 无（引擎站距 75） |
| t4 | 9,10,11 | **有** |

### 16.3 公共默认步行（慢速稳定）
```
max_step_size_angle 1.22 / x 50 / y 40
shift_amount 20, walk_height 175, step_height 20
fraction_still/on_ground 0.2, moving/in_air 0.6
phase_length 0.38, pid_step_size 0.03
max_normal_com_error 7.5 / max_acceptable 12.5
fwd_offset 2.5 / factor 0.5
pid_tilt 0.15 / roll 0.2 / com_x,y 1.0 / z 0 / arm 0
balance_* 0, toe/ankle_* 0
```

### 16.4 注意
- 机型步行远快于公共（phase≈0.034-0.068）
- `utwalk_ == pos_`（发布版用定位参数占位）
- 负参数合法
- **参数文件无法改尺寸/质量**（硬编码）
- `defaultParams_gazebo.txt` **只有注释，零参数**

---

## 17. 场地常量

```
FIELD_X=30, FIELD_Y=20 → HALF 15/10
GOAL_Y=2.1(宽), GOAL_X=0.6(深), GOAL_Z=0.8(高), HALF_GOAL_Y=1.05
PENALTY_Y=6.0, PENALTY_X=1.8, CORNER_Y=5.5
FIELD  = Rectangle((-15,10),(15,-10))
GRASS  = Rectangle((-30,20),(30,-20))   # 2倍，粒子边界
```

---

## 18. 核实状态

- **已核实 150 文件**
- CMake `SRCS` + `CORE_FILES` 全部编译单元已核实
- 剩余未核实（不影响改代码）：
  - 启动脚本：`start_penalty_*`、`start_fat_proxy`、`start_gazebo`
  - 优化脚本：`sample_start-optimization.sh`
  - 统计脚本：`stats/*.sh`、`gameMonitor.py`、`kickoff.pl`
  - 工具脚本：`scripts/*.sh`
  - 生成代码：`ikfast_left_foot.cpp`、`ikfast_right_foot.cpp`（**勿改**）
  - 元数据：`AUTHORS.md`、`LICENSE.md`、`Doxyfile`、`.gitignore`

---

## 19. 参考文献

| 主题 | 论文 |
|---|---|
| 代码发布 | MacAlpine & Stone, RoboCup 2016 |
| 步行引擎 | MacAlpine et al., AAAI 2012 |
| 优化方法 | MacAlpine & Stone, AIJ 2018 |
| 冠军队 | MacAlpine et al., RoboCup 2015 |
| 踢球 | Depinet et al., RoboCup 2014 |
| 接近球步行 | MacAlpine et al., RoboCup 2014 |
| 冠军 Agent | MacAlpine et al., AAMAS 2012 |
| 角色分配 | SCRAM (AAAI-15)；Positioning to Win (RoboCup 2012) |
| 队伍报告 | AI11-10, UT Austin, 2011 |
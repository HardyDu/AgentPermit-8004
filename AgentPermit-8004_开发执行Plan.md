# AgentPermit-8004｜开发、验收与学习计划

> **版本 3.1 · M1 至 M5 工程已交付 · GitHub 私有仓库**
>
> [M1 验收报告](docs/M1-验收报告.md) · [学习笔记](docs/learning/M1-身份与权限.md) · [测试输出](docs/evidence/M1-forge.txt)
>
> [M2 验收报告](docs/M2-验收报告.md) · [数字签名与 EIP-712 学习笔记](docs/learning/M2-多跳委派与执行许可.md) · [编译与测试输出](docs/evidence/M2-forge.txt) · [交易轨迹](docs/evidence/M2-trace.txt)
>
> [M3 验收报告](docs/M3-验收报告.md) · [授权边界学习笔记](docs/learning/M3-从回滚读懂授权边界.md) · [测试与轨迹](docs/evidence/M3-forge.txt)
>
> [M4 验收报告](docs/M4-验收报告.md) · [随机测试与 Gas](docs/learning/M4-随机测试与交易成本.md) · [交易测量](docs/evidence/M4-gas.json)
>
> [M5 验收报告](docs/M5-验收报告.md) · [演示与回执](docs/learning/M5-从提案到交易回执.md) · [从零走读与 90 秒提纲](docs/learning/从零走读AgentPermit.md)
>
> [GitHub 仓库](https://github.com/HardyDu/AgentPermit-8004) · [英文首页](README.md) · [架构说明](docs/ARCHITECTURE.md) · [中文回执页](docs/evidence/M5-demo.html)
>
> 本文是开发和验收的依据。M2 后负责人授权一次完成 M3 至 M5，分阶段验证并统一交付，写入自己的 GitHub。未指定公开可见性，先使用私有仓库。历史阶段报告保留当时的工程状态。

## 1. 我们要交付什么

**求职目标**　做一个面向 Web3 实习招聘、可在确认许可后公开的作品。面试官可以在本地复现一次成功交易和两种不同的拒绝，并从交易回执、余额与测试代码核实项目的安全主张。

**学习目标**　项目负责人能从一笔熟悉的 Swap 出发，独立解释谁有权花钱、谁签了什么、合约检查了什么，以及交易为什么成功或回滚。每个阶段都安排中文讲解、短练习和一道面试题。

**项目定位**　面向 Ethereum / Base 等 EVM 环境的多智能体权限委派与执行网关。复用 ERC-8004 身份，允许资金所有者限定 Agent 的目标合约、能力、金额、收款人和期限。AI 产生交易提案，独立策略服务决定是否签发一次性许可，链上网关决定能否执行。

### 1.1 用一笔交易理解项目

Alice 在本地模拟金库里有 500 个记账单位。她允许 Planner（规划者，Agent #101）在 30 分钟内单笔最多操作 100 个单位，可以兑换或转账，转账只能给 Bob。Planner 将这两项能力委派给 Executor（执行者，Agent #202），把上限降至 60，期限缩至 10 分钟。下表各场景独立恢复初始快照。示意身份 #101 和 #202 在 M5 参考注册表中的实际编号分别是 0 和 1。

初读时先记住三个词。**委派（Delegation）**规定可以做哪些事。**执行许可（Permit）**只批准其中一笔具体操作。**许可编号（nonce）**让网关记住这笔许可是否已成功用过，它与发交易的钱包账户 nonce 分开记录。

| 场景 | 发生了什么 | 应当看到的证据 |
|---|---|---|
| 正常执行 | Executor 提议给 Bob 转 40，策略批准，原样提交 | 交易成功，Alice 从 500 变为 460，Bob 增加 40，nonce 已用 |
| 签发前拒绝 | 模型提议给其他地址转 40，或给 Bob 转 80 | 策略拒绝，签名器未调用，无交易提交，余额不变 |
| 签发后拒绝 | 已批准给 Bob 转 40，提交前替换了收款人 | 本地链交易回滚，定位到 `CalldataHashMismatch`，余额与许可 nonce 不变 |
| 局部撤销 | Alice 撤销 #101 的转账能力，执行者仍为 #202 | 经过 #101 的旧转账许可失效，同一路径未过期、未用过的兑换许可仍可执行 |

两跳的期限从同一个起点计算。**60 是单笔上限**，多笔不同许可的累计支出不受这个数字约束。一次性许可限制同一笔执行，累计预算需要单独的记账规则。

### 1.2 已确认的范围与首版取舍

| 议题 | 决定 |
|---|---|
| 交付顺序 | 优先完成可复现、可讲解的实习作品，保留原有五个里程碑，允许修订协议与补足测试 |
| 身份 | 对接 ERC-8004 Identity Registry，Planner 与 Executor 分别拥有身份，每跳独立校验 |
| 安全范围 | 同时处理签发前的越权提案与签发后的参数篡改，分别提供证据 |
| 权限治理 | 逐跳不得扩权，允许相等。支持持续撤销、主动重新授权、两名不同复核人恢复，以及实际调用语义校验 |
| AI 演示 | 默认离线可复现，另交付可选真实 LLM 适配器。两种模式共用同一套策略和合约 |
| 工作方式 | 逐阶段验收、中文教学。从 M2 起由 Codex 开发与验证，停止使用 DeepSeek |

为了让首版便于本地验证，以下是**工程默认值**，后续如需改变，应先说明对接口、测试及教学案例的影响。

- 每套网关固定一条链、一个外部身份注册表和一个受支持的模拟金库。使用外部账户（EOA）签名，暂不覆盖智能合约钱包、代理操作员或跨链授权。
- 只执行 `SWAP` 和 `TRANSFER`。不接真实资金、不开放任意合约调用、不实现信誉与验证注册表。默认在 Anvil 上运行。
- 只承诺执行可编码、可验证的规则。价格是否划算、模型是否理解用户、两个地址背后是否为不同自然人，都需要额外证据。测试结果不构成生产安全审计或对所有提示词注入的防御保证。

---

## 2. 一笔交易经过哪些角色

```mermaid
flowchart TD
    U["资金所有者 Alice"] -->|"签署首跳委派"| P["Planner · Agent #101"]
    P -->|"签署下一跳委派"| E["Executor · Agent #202"]
    U -->|"独立确认的交易策略"| S["链下授权服务"]
    E -->|"不可信交易提案"| S
    S -->|"策略不符"| D["拒绝签发 · 无交易"]
    S -->|"签发一次性 Permit"| E
    E -->|"委派链 + Permit + 调用数据"| G["链上执行网关"]
    G -->|"逐跳查询身份、授权和暂停状态"| R["本地权限注册表"]
    R -->|"查询当前身份持有人"| I["ERC-8004 Identity Registry"]
    A["Guardian 与两名 Reviewer"] -->|"暂停与复核"| R
    G -->|"所有检查通过"| V["MockDeFiVault"]
    G -->|"检查失败"| X["交易回滚"]
```

### 2.1 先分清三个容易混淆的 owner

| 名称 | 示例 | 负责什么 |
|---|---|---|
| 资金所有者 `permit.owner` | Alice | 签首跳委派、确认策略、撤销或重新授权自己的能力。金库只能扣她本人的账 |
| 身份持有人 `ownerOf(agentId)` | Planner 或 Executor 的控制地址 | 控制该 Agent 的身份。中间 Agent 签署下一跳，最后一跳受托地址提交交易 |
| 合约管理员 `admin` | 本地治理账户 | 管理角色、配置和本协议内的永久吊销。管理权限不赋予代替 Alice 支出的权利 |

`gatewaySigner` 是链下授权服务的签名地址。`ExecutionPermitGateway` 是链上合约，负责验签和执行。Guardian 可暂停某项能力，Reviewer 只能复核。演示使用分离的角色地址，模型只接触生成提案所需的业务数据。

### 2.2 签发前与签发后各自负责什么

**签发前**，独立策略服务读取由资金所有者事先确认、模型无权修改的策略和有效委派。离线演示用受信任的本地配置表示已确认策略，注明此信任假设。策略限定账户、目标、动作、金额、收款人或最低输出、有效期。服务校验结构化提案、核对链上状态、自行编码调用数据并分配 nonce。字段缺失、含义不明、越界或状态不可读时拒绝签发，返回可追踪的原因。模型不得指定签名密钥、重写策略或直接访问交易发送器。

**签发后**，链上网关重新验证签名、整个委派链、实际调用内容、实时治理状态和 nonce。签发与上链之间发生的撤销或暂停，以执行时读取的状态为准。签发服务若误批，链上仍强制执行已签委派和合约中表达的规则。只存在于链下配置中的偏好依赖签发服务正确执行。

**两种拒绝需要分别举证。** 链下拒绝要能证明没有产生许可。链上拒绝要有真实本地链执行结果，不能只打印预设的错误消息。两条路径均不以模型是否听从提示词作为通过标准。

---

## 3. 协议规则与验收依据

### 3.1 外部身份与本地权限

ERC-8004 的身份注册表基于 ERC-721。完整身份由链、注册表地址和 `agentId` 共同确定。每套部署固定注册表地址，签名域绑定链和网关。演示中的 #101、#202 是示意编号，实际编号读取注册结果。[ERC-8004 身份规范](https://eips.ethereum.org/EIPS/eip-8004#identity-registry) · [ERC-721 所有权接口](https://eips.ethereum.org/EIPS/eip-721)

1. Agent 可以复用已有身份。需要创建演示身份时，调用外部注册表的标准注册接口，例如 `register(string agentURI)`。身份元数据用于说明身份，不授予支出权限。
2. 本地 `AgentDelegationRegistry` 只管理权限与治理，通过固定的外部注册表查询 `ownerOf(agentId)`。本地不再分配一套同名 ID。将当前身份持有人作为控制地址，是本项目首版的授权约定。`agentWallet`、元数据中的地址或 ERC-721 操作员均不自动获得执行权。
3. 每一跳的 `agentId` 指向**本跳受托方**，`delegatee` 必须与该身份当前持有人一致。首版的同一条链使用不同 Agent ID。未知身份、读取失败、持有人不匹配或本地永久吊销均拒绝。身份转给新地址后，原地址不能继续使用原路径。
4. `ownerOf` 只反映当前持有人。身份转出再转回时，单靠该查询无法识别中间历史。若要求转移后旧授权永久作废，需额外的生命周期记录。首版可由资金所有者主动撤销相关能力。
5. 单元测试使用本地替身，另用固定版本的 [ERC-8004 参考实现](https://github.com/erc-8004/erc-8004-contracts) 做独立互操作验证。记录来源、提交版本、运行方式、注册与查询结果、转移后旧地址被拒的证据。优先本地部署参考实现。若使用固定区块分叉，只从外部节点读取状态，注册、转移和断言均在本地分叉执行，不向公网广播。仅通过替身测试时，互操作项标为 `NOT TESTED` 或 `BLOCKED`，不得宣称已验证真实集成。

### 3.2 能力、委派和一次性许可

| 常量 | 值 | 约定 |
|---|---|---|
| `CAP_SWAP` | `0`，位值 `0x01` | 调用金库兑换 |
| `CAP_TRANSFER` | `1`，位值 `0x02` | 向指定地址转账 |
| `CAP_LEND` | `2`，位值 `0x04` | 保留编号，首版不允许授予或执行 |
| `MAX_HOPS` | `4` | 合法委派链为 1 至 4 跳，用户到 Planner 算第一跳 |

能力编号用于标识单项能力，位掩码用于描述集合。`0x03` 表示同时允许兑换与转账。拒绝空掩码、未支持的位和未知能力编号。

**委派记录 `DelegationHop`**　下表按计划签名字段的顺序列出，替代原有的全链单一 Agent 设计。

| 字段与类型 | 规则 |
|---|---|
| `uint8 hopIndex`、`address delegator`、`address delegatee`、`uint256 agentId` | 从 0 连续编号。首跳由资金所有者签名，此后由上一跳受托地址签名。每跳校验自己的身份 |
| `uint256 allowedCapsMask`、`uint256 maxValuePerCall`、`address allowedTarget` | 能力集合只能保持或缩小，单笔上限只能保持或降低，目标必须相同 |
| `address allowedRecipient`、`uint256 minOutFloor` | 首跳确定转账收款人及兑换最低输出下限，后续原样继承。转账生效时收款人非零。最低输出以模拟输出资产单位计，针对本次兑换，不能当成价格预言机 |
| `uint64 swapAuthVersion`、`uint64 transferAuthVersion` | 记录该资金所有者对本跳 Agent 的两项授权版本。签名覆盖两项，执行时只比较本次使用的能力 |
| `bytes32 prevHopHash`、`uint64 deadline` | 第一跳前序摘要为零。此后引用上一跳的结构体哈希。使用绝对截止时间，逐跳不得延长 |
| `bytes signature` | 由本跳委派人提供，随记录传输，排除在待签名字段之外 |

对相邻两跳，要求 `(nextMask & ~prevMask) == 0`、`nextMax <= prevMax`、`nextDeadline <= prevDeadline`。完全相等可以通过。任何执行都需满足 `block.timestamp <= deadline`。

**一次性许可 `ExecutionPermit`**　由独立的 `gatewaySigner` 签发。

| 字段与类型 | 执行时必须成立的关系 |
|---|---|
| `bytes32 delegationTipHash`、`address owner`、`address executor` | 链尾结构体哈希正确，owner 为首跳委派人，executor 同时等于末跳受托地址和 `msg.sender` |
| `uint256 agentId`、`uint8 capabilityId`、`address target` | 此处的 ID 仅指末跳 Agent。本次单一能力在授权集合内，目标等于被授权且受支持的金库 |
| `bytes32 calldataHash`、`uint256 value` | 原始调用数据的 `keccak256` 与签发值相同。value 等于实际扣账金额，必须大于零且不超过末跳上限 |
| `uint64 authVersion`、`uint64 policyVersion` | 前者与末跳该能力版本一致，网关另查每个上游 Agent 的对应版本。后者等于目标策略的实时版本 |
| `uint256 nonce`、`uint64 deadline` | 同一资金所有者下 nonce 只能成功使用一次。当前时间不晚于许可期限，许可期限不晚于末跳期限 |
| `bytes gatewaySignature` | 随许可传输，不加入许可自身的待签名字段 |

签名使用 [EIP-712](https://eips.ethereum.org/EIPS/eip-712) 和 [OpenZeppelin EIP712 / ECDSA](https://docs.openzeppelin.com/contracts/5.x/api/utils/cryptography)。签名域包括名称 `AgentPermit-8004`、域版本 `1`、当前 `chainId` 和执行网关地址 `verifyingContract`。文档版本与签名域版本分开管理。委派与许可使用不同的类型哈希，字段顺序、宽度和名称以 [PermitTypes.sol](src/libraries/PermitTypes.sol) 为准。

- `prevHopHash` 与 `delegationTipHash` 指向不含签名字节的 `structHash`。验签使用加入域分隔符后的摘要。记录完整的 `DELEGATION_HOP_TYPEHASH`、`EXECUTION_PERMIT_TYPEHASH` 类型字符串，并让 Solidity 与 Python 对同一公开样例独立计算、比对。
- EIP-712 规定结构化签名方法。防重放由网关的 `usedNonces[owner][nonce]` 负责。协议签名字段发生不兼容变化时应更新域版本和测试向量。

### 3.3 撤销、暂停与永久吊销

首先看作用范围。Alice 撤销 #101 的转账能力，只改变她自己的授权。Guardian 暂停 #101 的转账能力，会影响所有经过该 Agent 的转账。协议永久吊销 #101 时，涉及该身份的所有能力都失效。

| 操作 | 权限与状态键 | 状态变化 |
|---|---|---|
| `revokeCapability` | 资金所有者本人，`(owner, agentId, capId)` | 设为已撤销，递增该项 `authVersion`，发出 `CapabilityRevoked`。持续拒绝旧许可及新签许可 |
| `reauthorizeCapability` | 同一资金所有者，限已撤销项 | 清除撤销标记，再递增版本并发事件。仍需绑定当前版本的有效委派与许可 |
| `bumpPolicyVersion` | Admin 或 Guardian，`target` | 递增 `policyVersion`，该目标旧版许可失效，其他目标版本不变 |
| `pauseCapability` | Guardian，`(agentId, capId)` | 记录原因，暂停，开启新一轮复核并清零通过次数 |
| `submitReviewReceipt` | 获准的 Reviewer，按 Agent、能力和轮次提交 | 审核回执并按下述规则计数。达到门槛时发出 `CapabilityRecovered` |
| `revokeAgent` | 协议 Admin，`agentId` | 本协议内永久停用该身份。外部 ERC-8004 身份不被销毁，复核和用户重新授权均不能恢复其执行权 |

**初始授权与恢复。** 默认版本为 0、未撤销，单凭默认值没有任何支出权限，必须有资金所有者签署首跳的有效委派链。以转账为例，撤销时版本从 0 变为 1，重新授权时变为 2。原版本的转账委派与许可仍然无效。要再次转账，受影响的那一跳需绑定版本 2，后续各跳和许可也要匹配更新的哈希链。版本号可证明签名绑定了哪个版本，无法证明具体签署时间。对于同一份双能力委派，执行兑换时只核对兑换版本，所以原有兑换许可仍可用。

**独立复核。** 暂停期间才可受理复核。`receiptId` 全局唯一，重复提交报 `DuplicateReviewReceipt`。每份回执绑定当前轮次，旧轮次无效。复核人必须在授权名单中，且不能是该 Agent 暂停时或当前的控制地址。两名不同地址连续通过才恢复，换回执编号也不能让同一人重复贡献通过票。任何有效失败回执都清零并开始新轮次，历史回执依旧不可重用。恢复只解除暂停，不修改用户撤销状态。暂停期间旧许可不可用，恢复后仍未过期、未用且全部版本匹配的许可可以继续使用。

**复核期间身份发生变化。** 记录每轮开始时的身份持有人。处理回执时若当前持有人与记录不符，拒绝沿用本轮票数并保持暂停。Guardian 可在这种情况下调用 `restartReview` 重新读取持有人、开启新轮次并清零，原暂停记录保留。普通的重复暂停仍然报错。恢复前还要确认两名复核人均仍具备资格，复核人资格失效时同样允许重启该轮。

**查询与审计。** 保留 `isAgentActive`、`isCapabilityPaused`、`getCapabilityAuthVersion`、`getPolicyVersion`，增加撤销状态与复核轮次查询。所有治理变更均记录对象、操作者和变更后状态。非法角色、重复状态切换与永久吊销后的恢复请求应有明确的自定义错误。

### 3.4 网关按什么顺序判断一笔交易

入口保留 `executeWithPermit(hops, permit, callData)`，使用 `nonReentrant` 与 Checks-Effects-Interactions（先检查，再写状态，最后调用外部合约）。首版金额只表示金库内部记账金额，入口不接受原生 ETH，不转发 `msg.value`。

1. **边界**　检查跳数、有效编号、非零必要地址和支持的能力集合。
2. **逐跳委派**　核对首跳、索引、首尾衔接、前序摘要、身份编号、约束继承、时效和每一跳的签名。
3. **许可绑定与真实调用**　检查链尾、执行人、目标、能力、金额和期限，先核对调用数据哈希，再验签和解码。只允许下表定义的两种标准 ABI 调用。拒绝未知函数、畸形编码和多余数据。
4. **实时状态**　逐跳查询外部身份持有人和本地活跃、撤销、暂停及本次能力版本，再核对许可中的末跳版本与目标策略版本。任何一跳不满足就拒绝。
5. **一次执行**　检查 nonce 未使用，先标记再调用指定金库。成功发出 `PermitExecuted(owner, agentId, capabilityId, target, nonce, value)`，返回调用结果。目标失败时透传回滚，金库变动及本次 nonce 写入一同回滚。失败后仍有效的许可可以重试。

| 金库入口 | 网关应核对的业务含义 | 金库应产生的证据 |
|---|---|---|
| `swap(user, amountIn, minOut)` | 能力为 `SWAP`，`user == owner`，`amountIn == value`，`minOut >= minOutFloor` | 按公开的模拟兑换规则更新输入与输出余额，实际输出不足时回滚，成功发出 `SwapExecuted` |
| `transferOut(user, to, amount)` | 能力为 `TRANSFER`，`user == owner`，`amount == value`，`to == allowedRecipient` | 从该用户扣账，收款人入账，发出 `TransferExecuted` |

金库两个业务入口只允许绑定网关调用。部署脚本负责初始化模拟余额并验证绑定关系。网关自行拒绝的分支使用自定义错误，测试要断言具体原因，不能把任意回滚都当作目标规则生效。

---

## 4. 工程与协作约定

### 4.1 技术栈和计划目录

- **合约**　Solidity `^0.8.24`，本项目编译器固定为 `0.8.24`，优化器开启、`optimizer_runs = 200`、`via_ir = true`。选择与之兼容的 OpenZeppelin Contracts v5 具体版本，锁定 Foundry、forge-std 和依赖版本。外部参考实现有不同工具链要求时隔离构建并记录，不悄悄更换主工程编译器。
- **验证**　使用 [Foundry](https://www.getfoundry.sh/forge/index.html) 的 Forge、Cast、Anvil。Fuzz 每项至少 256 次。不变量测试单列运行次数与序列深度。部署脚本默认仅使用本地链。
- **演示**　Python 3.10+，使用轻量依赖与本地链通信。安装好工具和依赖后，默认路径断网可用，无需付费 API Key。真实模型依赖单独安装。
- **语言**　公开合约注释、错误名称、测试名称、README 和架构文档使用专业英文。开发计划、教学讲解和阶段复盘使用中文，首次引入术语时保留英文名称。

以下列出实际交付的主要目录，括号表示主要交付阶段。

```text
AgentPermit-8004/
├── foundry.toml · .gitignore · 依赖版本记录                       (M1)
├── src/
│   ├── interfaces/IERC8004IdentityRegistry.sol                  (M1)
│   ├── interfaces/IAgentDelegationRegistry.sol                  (M1)
│   ├── interfaces/IMockDeFiVault.sol                            (M2)
│   ├── libraries/PermitTypes.sol · PermitHashing.sol             (M1–M2)
│   ├── AgentDelegationRegistry.sol                              (M1)
│   ├── ExecutionPermitGateway.sol                               (M2)
│   └── mocks/MockIdentityRegistry.sol · MockDeFiVault.sol        (M1–M2)
├── test/
│   ├── Registry.t.sol · IdentityInterop.t.sol · ReviewRecovery.t.sol (M1)
│   ├── BaseTest.t.sol · DelegationAndPermit.t.sol                (M2–M3)
│   ├── PermitHashing.t.sol · MockDeFiVault.t.sol                 (M2)
│   ├── GatewayIdentityInterop.t.sol · helpers/ · fixtures/        (M1–M3)
│   ├── GatewayGovernance.t.sol · PermitBoundary.t.sol             (M3)
│   └── PermitGatewayFuzz.t.sol · PermitGatewayInvariant.t.sol     (M4)
├── script/DeployLocal.s.sol · .gas-snapshot                      (M4)
├── .github/workflows/verify.yml                                 (M4–M5)
├── demo/                                                        (M5)
│   ├── __main__.py · policy.py · signer.py · protocol.py
│   ├── local.py · gas.py · receipts.py · scenarios.py · viewer.py
│   └── fixtures/ · providers/ · tests/ · requirements.txt
├── README.md · docs/ARCHITECTURE.md                             (M5)
└── docs/learning/                                               (逐阶段)
```

### 4.2 分工和阶段门禁

1. **项目负责人**已授权连续完成剩余阶段。每阶段保留独立验收证据，最后统一讲解。公网资金、付费模型调用及第三方活动投递须单独指定。
2. **Codex** 先用中文解释本阶段要解决的问题、涉及的文件和通过标准，再拆分任务。负责核心设计、整合、逐项审查实际差异，独立运行验证并解释结果。
3. **协作与凭据**　从 M2 起不再通过 OpenCode 或其他方式使用 DeepSeek 进行开发，也不读取其凭据。保留文件系统沙箱和已有改动。仅使用隔离测试角色，禁止将私钥写入项目、日志或报告。
4. **教学**沿用“先预测，再看代码和交易记录，最后自己复述”的顺序。每次只提出一道主要问题，依据回答纠正概念。动手练习可选，Codex 承担完整验证，不把运行测试的职责转交给学习者。
5. **每阶段终点**都运行 `forge test -vvv` 全量回归，并执行本阶段专项检查。禁止跳过规定用例、用空函数或 TODO 代替交付。报告中列出命令、版本、通过与失败数量、证据、未验证项和剩余风险。未满足必需条件时先解决本阶段问题，不能直接进入下一阶段。

---

## 5. 五个里程碑

| 阶段 | 交付重点 | 学习者应能独立说明 | 当前状态 |
|---|---|---|---|
| M1 | 身份接入、治理与互操作 | 谁拥有身份，谁有权动用资金 | 28 项测试通过，已获准进入 M2 |
| M2 | 多跳签名、网关、金库 | 一笔交易从签名到执行的完整过程 | 新增 22 项，全量 50 项通过，已获准继续 |
| M3 | 安全边界与回归测试 | 哪一条规则导致拒绝，如何证明 | 新增 40 项，全量 90 项通过 |
| M4 | Fuzz、不变量、Gas、持续集成 | 测试覆盖范围和多跳成本 | 97 项通过，8 组交易 Gas 实测，CI 通过 |
| M5 | 离线演示、可选模型适配器、英文文档 | 现场演示、解释取舍与局限 | 32 项 Python 测试、5 组场景通过。真实模型推理 NOT TESTED |

### M1　Foundry 工程、身份接入与治理

**交付**　检查 Windows / WSL 现有工具链，选定可复现的运行环境并记录版本。保留当前目录与已有文档，初始化工程、锁定依赖，完成身份查询接口、权限注册表、类型定义、本地替身及参考实现互操作测试。

**必须验证**

- 已注册身份可以查询，未知身份拒绝，身份转移后当前持有人变化可见。用参考实现独立验证注册、查询、转移，区分外部身份与本地永久吊销。
- 覆盖不同用户、不同 Agent、不同能力的隔离，撤销与重新授权的状态和版本变化，目标策略版本更新与角色权限。
- 覆盖重复回执、同一复核人换编号、失败清零、旧轮次拒绝、两人恢复、控制人不得自审、永久吊销不可恢复。首票后模拟身份转移或复核资格变化，确认旧票不能沿用，重启复核后仍保持暂停。检查关键事件与错误。
- `forge build` 零错误、零警告，`forge test -vvv` 全绿。互操作测试如单独运行，另附完整命令与结果。缺少该项证据时明确标记 M1 未完整验收。

**中文教学**　从之前 Swap 项目里的钱包地址讲起，解释 `msg.sender`、`mapping`、事件、回滚、ERC-721 身份与业务授权的区别。用 Alice、#101 和 #202 画一张角色表，预测撤销 #101 转账后哪些状态会改变。

**面试题**　ERC-8004 已经能查到 Agent 的持有人，为什么还需要单独的权限注册表？

### M2　多跳委派、执行网关与模拟金库

**交付**　实现第 3 节的链上网关与金库。建立 `BaseTest` 的隔离角色、委派链构造和 `signHop`、`signPermit` 测试辅助方法。明确部署顺序，验证网关与金库的唯一绑定。

**本地验证设置**　M2 在 Forge 的隔离 EVM 中依次部署身份表、权限表和金库，预置 Alice 的 500 个模拟 USDC，再部署网关，由金库部署者完成一次性绑定。输入保留 6 位小数，输出保留 18 位小数。模拟汇率固定为 2,000 个 USDC 兑换 1 个 WETH。签名样例按 [钱包格式 JSON](test/fixtures/eip712/transfer.json) 交叉核对，Python 比对和本地链演示分别按后续阶段计划执行。

**必须验证**　`forge build` 成功且全量测试通过。至少跑通两跳兑换、两跳转账和三跳逐级缩权。覆盖单跳、四跳和限制完全相等的合法边界。对比执行前后余额、事件、nonce、签名域与链尾摘要。验证中间身份和末跳身份均会实时查询，并核对第 1 节的正常示例。

**中文教学**　沿一笔 40 单位转账读交易轨迹，解释 ABI、函数选择器、`calldata`、EIP-712、结构体哈希与 nonce。手算两跳后的能力集合、最终金额上限和最晚执行时间。

**面试题**　Alice、Planner 和授权服务分别签了什么？为什么还要检查提交交易的 `msg.sender`？

### M3　授权边界与回归测试

**交付**　在 `test/DelegationAndPermit.t.sol` 中保留以下 12 个原计划具名用例。一个用例包含多种约束时，使用独立子场景或增加命名测试，每次只改变待验证的条件。保持其他前置条件有效，先有成功对照，再断言指定拒绝原因和状态变化。

| 必须保留的测试 | 验收重点 |
|---|---|
| `test_HappyPath_TwoHopSwapAndTransfer` | 同一条双能力委派用两份不同许可完成两种操作 |
| `test_HappyPath_ThreeHopMonotonicNarrowing` | 三个独立身份，能力、限额、期限逐级生效 |
| `test_Revert_PromptInjection_TamperedRecipientCalldata` | 签发后收款人变更，报 `CalldataHashMismatch`，相关余额和 nonce 不变 |
| `test_Revert_PromptInjection_ExceedsValueCap` | 超过委派上限时由限额规则拒绝，补充等于上限的成功对照 |
| `test_PartialRevocation_BlocksTransferWhileKeepingSwapAlive` | 撤销转账后旧转账许可失效，旧兑换许可仍成功 |
| `test_Revert_PermitReplayAttack` | 首次成功，再次提交报 `NonceAlreadyUsed`，没有第二次扣款 |
| `test_Revert_CrossHopPrivilegeEscalation` | 分别验证扩大能力、提高上限、延长期限、变更目标被拒绝 |
| `test_LocalizedPause_IsolatesOneCapabilityAndRecoversAfterConsecutiveReviews` | 暂停不影响其他能力，验证回执与复核人去重、失败清零、两人连续通过 |
| `test_Revert_ExpiredHopOrPermit` | 分开验证过期委派、过期许可与截止时刻相等的合法边界 |
| `test_Revert_PolicyVersionMismatch` | 更新策略使旧许可失效，有效新许可仍可执行 |
| `test_Revert_RevokedAgentCannotRecover` | 永久吊销优先于复核恢复和用户重新授权 |
| `test_Revert_ReentrancyAttack` | 本地隔离测试金库验证嵌套执行被拒，核实没有重复记账 |

**新增验收场景**

- 对中间 Agent 与末跳 Agent 分别执行身份转移、暂停、撤销及永久吊销。对照不经过该 Agent 的路径，验证影响范围。
- 覆盖撤销期间的新许可、重新授权后的旧委派、绑定新版本的有效路径，以及恢复暂停不能清除用户撤销。
- 覆盖零跳、超长链、错误索引或前序摘要、错误签名人或签名域、错误提交者、许可晚于委派到期、未知能力、不同 owner 使用同一 nonce。
- 分别验证实际函数、扣账人、收款人、金额、最低输出、非零 ETH、调用编码与已签规则的一致性。对语义校验采用哈希和签名均有效的测试夹具，避免误把哈希拒绝归功于业务规则。
- 验证金库拒绝直接业务调用，目标回滚时状态与 nonce 一同回滚。在 M5 另测链下策略，不能用合约测试代替签发前验证。

**验收命令**　先运行 `forge test --match-contract DelegationAndPermitTest -vvv`，再运行 `forge test -vvv`。两者都必须通过。

**中文教学**　读一条失败轨迹，预测预期错误、金库余额和 nonce，再核对实际测试断言。

**面试题**　如果一个测试只断言“交易回滚了”，它还缺少什么证据才能说明预期规则生效？

### M4　Fuzz、不变量、Gas 与持续集成

**交付**　实现 `PermitGatewayFuzz.t.sol`、`PermitGatewayInvariant.t.sol`、`script/DeployLocal.s.sol` 和 CI。部署脚本在 Anvil 完成角色、身份、注册表、网关和金库初始化。保留 Sepolia / Base Sepolia 的配置说明，公网广播另行授权。

| 随机测试，每项至少 256 次 | 如何判断结果 |
|---|---|
| `testFuzz_NarrowingLimitsAlwaysEnforced` | 分开生成有效和无效的掩码、金额与上限，用独立计算的允许条件检查结果 |
| `testFuzz_AnySingleBitFlipInCalldataReverts` | 从确实能成功的调用出发，随机翻转一个有效位置的比特，保留原许可，断言数据哈希不符 |
| `testFuzz_DeadlineMonotonicity` | 组合各跳期限、许可期限和当前时间，验证大小关系及相等边界 |
| `testFuzz_UniqueNonceCannotReplay` | 任意 nonce 在同一 owner 下最多成功一次，验证失败回滚与不同 owner 的相互隔离 |

**不变量**　从每项 128 轮、每轮最多 32 步开始，记录实际参数。用独立状态模型跟踪授权、暂停、复核、执行和失败回滚的连续操作。始终核对同一许可不会重复扣账、被撤销或吊销的权限不能执行、复核门槛未满足时不能恢复、无关能力的版本不被改变。报告成功执行次数及各类状态转换覆盖，排除所有调用都被拒绝造成的虚假通过。失败时保存可复现的随机种子与最短已知序列。

**Gas 与 CI**　运行 `forge fmt --check`、`forge build`、`forge test -vvv`、`forge snapshot --threads 4`，生成 `.gas-snapshot`，使用 `forge snapshot --threads 4 --check` 比较。另从 Anvil 成功交易回执中读取 `gasUsed`，固定编译器、优化参数、链配置、业务输入与初始存储条件，比较 1–4 跳的兑换和转账。把整笔交易的 Gas 用量与测试函数快照分栏展示。CI 执行格式、构建、测试及快照检查，不依赖模型密钥。M5 增加 Python 策略测试与离线演示检查。

**中文教学**　比较一个固定用例、一次随机输入与一串连续操作。读取实测表，算出每增加一跳的 Gas 差值，结合身份查询和签名校验解释变化。

**面试题**　为什么 256 次随机测试全绿仍不能证明所有输入都安全？

### M5　双模式演示、英文文档与求职展示

**交付**　实现独立策略模块、签名模块、Python 演示和可选模型适配器。沿用第 1 节的同一套业务数据，让面试官能在几分钟内看到正常执行、签发前拒绝、签发后拒绝，并可继续演示部分撤销与恢复。

| 模式 | 运行要求 | 必须留下的证据 |
|---|---|---|
| 离线模式，默认 | 固定正常和异常提案，无模型调用，向真实本地 Anvil 合约提交交易 | 策略决策、签发与发送次数、交易哈希、回执状态、事件、余额、nonce。回滚原因由调用轨迹或相同状态下的重放解码 |
| 可选真实 LLM 模式 | 模型只输出结构化交易提案，复用相同策略、签发、执行路径。模型与费用来源由负责人指定 | 适配器离线测试、脱敏提案及真实调用状态。模型没有产生异常提案时如实记录，固定样例与真实输出分别标记 |

默认离线场景要能脱离模型服务独立运行。真实模型适配器是交付项，实际联网调用取决于授权和可用凭据。没有实测时标为 `NOT TESTED`，不得把固定样例声称为真实模型结果。两种模式均不得向模型发送私钥或授权服务凭据。

**文档与复现**

- 对照第 3.2 节的同一组公开样例，在 Python 与 Solidity 两侧逐项比对类型哈希、结构体哈希、签名域和最终摘要。策略测试应覆盖正常提案、缺失字段、越界金额、错误收款人，以及链上状态不可读时拒绝签发。

- 英文 `README.md` 提供项目定位、与实际状态相符的徽章、Mermaid 架构图、快速开始、离线演示、可选模型配置、实测 Gas、威胁与测试函数对照表、已知局限。许可证类型在公开发布前确认。
- 英文 `docs/ARCHITECTURE.md` 说明信任边界、身份互操作范围、状态机、EIP-712 域和完整类型哈希、可核对的样例摘要、错误语义、依赖版本与参考来源。
- 中文 `docs/learning/` 整理各阶段角色图、交易轨迹、复盘题和一份 90 秒项目讲解提纲。面试陈述应区分本人理解与决策、AI 辅助内容、实测结果及尚未验证的部分。
- 在干净副本验证依赖安装和 `forge test -vvv`，复核 README 的 `forge install`、本地部署、Python 测试及离线演示命令。再断网运行默认演示，核对第 1 节的四组证据。确认仓库中没有实际 `.env`、明文私钥、访问令牌、敏感日志或无关生成文件。
- 负责人已指定写入其 GitHub。仓库默认私有。公开、置顶、修改简历与对外联络另行决定。

**中文教学**　由学习者用 90 秒讲一遍“用户授权了什么、模型改变了什么、哪一层拒绝、拿什么证明”，再现场对照回执和余额。

**面试题**　如果模型或签发服务做了错误判断，链上合约仍能保证什么？哪些风险仍然存在？

---

## 6. 每阶段如何交接

每阶段只提交一份简明的中文报告，同时把可复用的知识点整理进该阶段的学习笔记。报告应能让未参与实现的人复核结论。

| 报告栏目 | 应回答的问题 |
|---|---|
| 阶段结论 | 哪些验收项已经达到，哪些仍未达到？ |
| 交付与分工 | 改动了哪些文件，核心设计为什么这样选，哪些由协作者完成，Codex 如何独立复核？ |
| 验证证据 | 在什么环境执行了哪些命令？通过、失败、跳过各多少？对应的测试、回执或日志在哪里？ |
| 限制与风险 | 哪些只在替身环境验证，哪些依赖外部条件，哪些尚未测试？ |
| 教学复盘 | 用一个实际例子解释本阶段核心概念，给出一个可选练习和一道问题，结合回答反馈 |
| 下一步 | 记录下一阶段范围，完成全部已授权阶段后交接 |

验收项分别使用 `PASS`（证据满足要求）、`PARTIAL`（部分完成）、`FAIL`（结果不符合预期）、`NOT TESTED`（未验证）、`BLOCKED`（有明确阻塞）。没有运行过的检查不填通过。确认完成后更新第 5 节的进度表。

**当前阶段**　M1–M5 已完成本地演示版交付。仓库为私有，真实模型推理与公网部署未执行。面向具体活动的报名和投递尚未进行。复验入口见 [M5 报告](docs/M5-验收报告.md)。

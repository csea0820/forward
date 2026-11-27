# LifeMate AI Agent与Memory架构设计

**版本：** MVP 1.0  
**核心目标：** 让AI真正理解用户的长期目标、生活变化和行为经历，而不是每次聊天都从零开始。

## 1. 核心架构

建议采用：

**一个主Agent + 业务工具层 + Memory服务 + 事件调度系统。**

```text
                iOS App (SwiftUI)
                       |
                       v
                 Backend API
                       |
              Conversation Service
                       |
                       v
                  Main Agent
                       |
          +------------+------------+
          |            |            |
          v            v            v
      Context       Tool         Response
      Builder       Router       Generator
          |            |
          v            v
      Memory       Business Tools
      Service          |
          |            |
          v            v
      PostgreSQL    Goals / Tasks
      + pgvector    Life Events
          |
          v
     Memory Extraction
     & Consolidation

                 Event Scheduler
                       |
                       v
                Proactive Agent
                       |
                       v
                APNs Push Service
```

主Agent负责理解和决策，业务工具负责执行，Memory负责长期记忆，调度系统负责主动陪伴。

不要让LLM直接访问数据库。

## 2. Agent核心职责

主Agent需要完成六类任务：

1. 理解用户表达。
2. 判断用户意图。
3. 检索相关记忆。
4. 查询当前业务状态。
5. 决定是否调用工具。
6. 生成自然、符合用户状态的回应。

常见意图：

| 意图 | 示例 | 对应工具 |
|---|---|---|
| 创建目标 | 我想开始学英语 | create_goal |
| 记录行动 | 今天跑了3公里 | record_activity |
| 查询目标 | 最近英语学得怎么样 | get_goal_detail |
| 调整计划 | 最近太忙了，每天改成10分钟 | update_goal |
| 暂停目标 | 我想先暂停健身 | update_goal_status → paused |
| 恢复目标 | 我准备重新开始了 | update_goal_status → active |
| 完成任务 | 今天的英语听力做完了 | update_task → completed |
| 暂停任务 | 这个任务先放一放 | update_task → paused |
| 放弃任务 | 这条不用做了 | update_task → abandoned |
| 情绪表达 | 感觉最近什么都没做好 | retrieve_memories + 自然回应 |
| 价值反思 | 我还应该继续做这个产品吗 | retrieve_memories + start_reflection |

意图分类不需要单独训练模型，MVP阶段可以让LLM完成结构化判断。

工具命名与状态取值统一：不再使用`update_goal_plan`、`resume_goal`这类动作专用工具，恢复和暂停都通过`update_goal_status`完成，避免同一状态语义出现多条写入路径。

## 3. Tool设计

建议提供以下工具。

### 用户上下文

- get_user_profile
- get_current_life_state
- retrieve_memories
- get_recent_activity

### 目标管理

- create_goal
- update_goal
- get_goal_detail
- list_goals
- update_goal_status

### 阶段与任务

- create_milestone
- create_task
- update_task
- list_tasks

### 行动记录

- record_activity
- get_goal_activity_history

### Memory

- save_memory
- update_memory
- delete_memory

### 复盘

- start_reflection
- save_reflection

### 重要设计

Tool需要有明确的参数Schema、权限校验和返回结构。

例如create_goal：

```json
{
  "title": "学习英语口语",
  "description": "提升日常交流能力",
  "motivation": "希望能够独立进行英语交流",
  "domain": "学习",
  "target_date": null,
  "priority": "medium"
}
```

工具返回：

```json
{
  "success": true,
  "goal_id": "uuid",
  "status": "planning"
}
```

参数说明：`motivation`对应goals表的`motivation`字段，`domain`是用户可读的领域名，服务端负责解析成`domain_id`，解析不到时先向用户确认归属，不要静默创建新领域。模型不需要也不应该提供`user_id`、`version`、`source`等字段，这些由服务端根据登录态填充。

不能让模型直接修改数据库字段。

所有工具必须校验：
- 当前登录用户是否有权限。
- 目标是否属于该用户。
- 字段是否合法。
- 状态流转是否允许。
- 是否需要用户确认。

### 状态写入约束

状态定义的唯一业务标准见《产品需求文档》3.3，存储取值和流转表见《数据库详细设计》4.5。

- `update_task`只接受`todo`、`in_progress`、`completed`、`paused`、`abandoned`五种持久化状态。`overdue`是服务端根据`due_at`动态计算的展示状态，任何工具调用传入`overdue`一律拒绝并返回参数错误。
- `update_goal_status`只接受`planning`、`active`、`paused`、`needs_recovery`、`completed`、`abandoned`。
- 目标和任务是两套独立枚举，不允许交叉写入，也不允许因为任务全部逾期就自动把目标改为`needs_recovery`。
- 每次状态写入都要同步维护对应时间戳字段（`completed_at`、`paused_at`、`abandoned_at`），并写入一条`life_events`。
- 状态枚举在后端集中定义，客户端通过接口获取展示文案，避免多处硬编码。

## 4. Memory架构

Memory是LifeMate最重要的能力之一。

建议采用五层记忆体系。

### 4.1 Profile Memory

稳定个人画像。

例如：
- 用户从事什么工作。
- 长期兴趣是什么。
- 用户偏好的沟通方式。
- 用户通常有哪些时间限制。

此类记忆更新频率较低。

### 4.2 Goal Memory

目标相关记忆。

例如：
- 为什么想做这个目标。
- 目标的长期意义。
- 曾经制定过哪些计划。
- 用户为什么暂停。
- 曾经遇到过什么困难。

Goal Memory需要关联goal_id。

### 4.3 Episodic Memory

重要经历记忆。

例如：
- 第一次完成5公里跑步。
- 完成了个人产品的第一个版本。
- 因工作变化暂停学习。
- 曾经成功恢复某项习惯。

这类记忆帮助AI在未来对话中引用具体经历。

### 4.4 Behavioral Memory

行为模式。

例如：
- 用户经常在工作繁忙时暂停个人计划。
- 用户更喜欢短时间、低门槛的行动。
- 用户在获得阶段性成果后更容易继续推进。

注意：行为模式属于推断，不是事实。必须具备足够的历史证据，并允许用户纠正。

### 4.5 Current State Memory

当前生活状态。

例如：
- 最近工作比较忙。
- 近期有家庭事务。
- 最近精力不足。
- 当前重点目标发生变化。

此类记忆需要设置有效期，不能把短期状态永久保存。

## 5. Memory生成流程

不要在每条聊天消息之后无条件保存Memory。

建议流程：

```text
用户发送消息
      |
      v
Agent理解消息
      |
      v
判断是否包含有价值的新信息
      |
      v
提取候选Memory
      |
      v
检查已有Memory
      |
      v
判断是否重复或冲突
      |
      v
确定是否需要用户确认
      |
      v
保存 / 更新 / 暂不保存
```

Memory提取的候选结构：

```json
{
  "memory_type": "goal_context",
  "content": "用户希望通过学习英语提升日常交流能力",
  "importance": 4,
  "confidence": 0.92,
  "source_type": "chat",
  "requires_confirmation": false,
  "goal_id": null,
  "validity_days": null
}
```

字段命名与`memories`表保持一致：使用`goal_id`而不是`related_goal_id`。`requires_confirmation`和`validity_days`不落库，分别对应写入后的`status='pending'`和`valid_until`计算。

建议规则：

- 用户明确表达的长期目标：可以保存。
- 用户明确表达的偏好：可以保存。
- AI推断的行为模式：先作为候选记忆。
- 临时情绪和短期状态：谨慎保存，并设置有效期。
- 涉及敏感信息：不应默认提取和长期保存。
- 用户明确要求不记住的信息：不得写入Memory。

## 6. Memory检索流程

每次对话不应该加载全部记忆。

建议采用多路检索：

1. 用户画像：固定加载少量关键资料。
2. 目标记忆：根据当前目标ID加载。
3. 语义检索：从pgvector寻找相关记忆。
4. 时间检索：获取最近7～30天的重要事件。
5. 行为模式：只加载与当前问题有关的模式。

检索结果经过排序和去重后，组成上下文。

排序可以综合：
- 语义相关度
- 重要性
- 时间新鲜度
- 用户确认程度
- 记忆有效状态

注意：语义相似不代表事实正确。涉及当前目标状态、截止时间、任务完成情况时，必须查询业务数据库，不应仅依赖Memory。

## 7. Context Builder

每次调用LLM之前构建上下文。

建议包括：

```text
System Rules
  - 产品角色和沟通风格
  - 隐私规则
  - 工具调用规则
  - 不编造用户经历

User Profile
  - 用户基本画像
  - 沟通偏好

Current Goals
  - 当前重点目标
  - 目标状态
  - 最近进展

Relevant Memories
  - 与当前问题有关的长期记忆

Recent Events
  - 最近7～30天的行动和生活变化

Conversation History
  - 当前对话最近若干轮

Current User Message
  - 用户当前输入
```

不要把所有历史聊天内容塞进Prompt。

建议设置上下文预算，优先保证当前问题、业务状态和相关记忆。

## 8. 中断检测与恢复

这是LifeMate区别于普通AI聊天产品的重要能力。

### 8.1 检测规则

MVP采用规则引擎，不需要训练专门模型。

判定依据统一为`life_events`中`status='confirmed'`的最近一条记录，不读取`tasks.status`，也不把`pending`状态的AI抽取事件算作行动。

- 普通目标7天无行动记录：进入观察。
- 高优先级目标3～5天无进展：可以进行轻量检查。
- 用户主动暂停：不触发提醒。
- 用户明确表示近期很忙：延长观察周期。
- 用户关闭该目标提醒：不触发。
- 目标已经完成或放弃：停止检测。
- 任务逾期不作为目标中断的判定条件，逾期只影响任务展示。

注意：没有打卡不代表没有行动。用户可能只是没有记录。

因此，系统只能判断“缺少记录”，不能直接判断“用户放弃了”。

### 8.2 恢复策略

AI先理解原因，再选择建议。

| 原因 | 建议策略 |
|---|---|
| 时间不足 | 缩小行动规模 |
| 工作或家庭事务 | 重新安排时间 |
| 任务太难 | 拆解为更小步骤 |
| 缺少反馈 | 回顾真实成果 |
| 兴趣下降 | 重新确认目标价值 |
| 目标已不重要 | 支持用户调整或放弃 |

### 8.3 恢复对话示例

“之前你提到想做一个自己的iOS产品。最近一段时间我们没有记录到新的进展。

我不确定你是最近比较忙，还是对这个想法有了新的考虑。现在还想继续做吗？”

选项：
- 继续，但调整计划
- 最近太忙，先暂停
- 想重新考虑目标
- 暂时不聊这件事

这类消息应该让用户感觉被理解，而不是被催促。

## 9. 主动陪伴架构

建议分成两个系统：

**规则调度层：**
- 判断是否满足触达条件。
- 检查免打扰时间。
- 检查用户频率限制。
- 检查目标状态。
- 去重和取消过期事件。

**AI生成层：**
- 获取目标和记忆。
- 理解用户最近状态。
- 生成自然语言内容。
- 评估是否真的值得触达。

MVP建议：
- 每周主动触达不超过2～3次。
- 每天最多1次。
- 允许用户关闭特定目标提醒。
- 用户没有响应，不连续追问。
- 主动消息不应全部变成任务催促。

## 10. Agent执行安全

工具调用需要分级：

**低风险：**
- 查询目标。
- 查询历史。
- 查询记忆。

可以直接执行。

**中风险：**
- 创建目标。
- 创建任务。
- 记录行动。

需要明确用户意图；存在歧义时先确认。

**高风险：**
- 删除目标。
- 放弃目标。
- 批量修改计划。
- 删除长期记忆。

必须获得用户明确确认。

## 11. 技术实现建议

iOS客户端：
- SwiftUI
- URLSession
- SwiftData或轻量本地缓存
- UserNotifications
- Sign in with Apple

后端：
- Java Spring Boot
- Spring AI或自定义LLM调用封装
- PostgreSQL
- pgvector
- Redis（后续按需要引入）
- APNs

AI层：
- 支持Tool Calling的LLM。
- Embedding模型。
- 可替换的模型适配层。
- 结构化输出校验。

MVP阶段不需要多Agent，也不需要复杂知识图谱。

## 12. 核心评估指标

Memory：
- 记忆提取准确率
- 重复记忆比例
- 记忆冲突率
- 用户纠错率
- 相关记忆召回率

Agent：
- 工具调用成功率
- 错误操作率
- 用户确认后执行成功率
- 回答事实准确率

陪伴：
- 主动消息打开率
- 用户回应率
- 目标恢复率
- 恢复后7天再次行动比例

**最终原则：LifeMate的AI不应该表现得无所不知，而应该能够准确记住用户真正说过、做过和在意的事情。**
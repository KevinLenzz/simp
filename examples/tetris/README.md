# Simp 俄罗斯方块

使用 Simp 和 raylib-lua 制作的简易俄罗斯方块：

- `src/Tetris.simp`：纯 Simp 规则模块，不依赖图形库。
- `src/main.simp`：窗口、输入、绘制和游戏循环。
- `test/TetrisTest.simp`：纯规则回归测试。
- `vendor/raylib-lua/`：上游 raylib-lua 源码快照，保持原样。
- `test.sh`：编译并运行规则测试，构建上游 `raylua_s` 后做无窗口冒烟测试。

## 操作

| 按键 | 功能 |
| --- | --- |
| 左/右方向键 | 左右移动 |
| 下方向键 | 软降（每格 +1 分） |
| 上方向键 / X | 顺时针旋转（带踢墙） |
| Z | 逆时针旋转 |
| 空格 | 硬降（每格 +2 分并锁定） |
| C / 左 Shift | Hold 暂存，每块一次 |
| P | 暂停 / 恢复 |
| R | 重新开始 |
| Esc | 退出 |

## 规则

- 10×20 棋盘、7-bag 随机出块、四向旋转与 SRS 踢墙表。
- 幽灵落点、Next 3 队列、Hold 交换。
- 消行计分：1/2/3/4 行分别 100/300/500/800 × 当前等级；每 10 行升一级并加速。
- 顶部生成碰撞即游戏结束，可随时按 R 重开；暂停期间冻结全部操作。

```sh
bash examples/tetris/test.sh
# 正常运行（需要图形会话）：先按 test.sh 的方式构建 raylua_s，再运行
./simp build --bundle -o /tmp/tetris.lua examples/tetris
# raylua_s /tmp/tetris.lua
```

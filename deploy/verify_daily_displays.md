# 相册模板真机投屏验收

使用安装了 Pillow 的 Python 3.10 或更高版本。待云端和手机都更新后，记录验收起点。在 App 里点目标模板的 Drop，检查 E590 显示的成图。要验收多张时，等上一张刷新成功再投下一张。

从同一部手机、同一账号的 `Documents/echo-display-*` 目录导出 `display-timings.json`、`history.json` 和每个待验收模板最新记录的 `image.uri` 对应的原名 PNG。建议同时导出同目录的 `automation.json`，以便识别当前任务是否已结束。不要混用旧导出或改动原文件。验收文件包含个人照片，仅在本地核对。

## 单独验收宠物星球 1.2.0

在「更多主题 → 宠物&儿童 → 宠物星球」手动点一次 Drop。使用本次安装后的起点和当前设备 ID 核对同一笔新任务。

```sh
python3 deploy/verify_daily_displays.py /private/tmp/echo-display-1234-abc \
  --device-id "$DEVICE_ID" --since "$STARTED_AFTER" --template-id petplanet_model_1
```

核对 1800 × 2400 PNG 与云端文件的摘要、发布版本和 E590 显示回执，并单独记录用户的实屏反馈。设备连接中断时先追踪原发布，避免重复投屏。后端的 `album_report` 只统计不同原片。C01 要求 3 至 14 张，C02 至 C05 依次要求 2、2、1、0 张，待处理须为零。测试构建的 `visibleDecorCount` 统计可见实物抠图，`secondaryLayers` 另含球体，`derivedCharms` 仅计景片贴纸。目视核对画面丰富度、宠物与承托接触、主体清晰度、遮挡和裁切。记录未评价的部分。详见[本次验收范围](../docs/petplanet-1.2.0-20261224.md)。

## 按模板单独验收

从项目根目录运行对应命令。把示例目录、设备 ID 和带时区的验收起点换成本次实际值。时间也可传 13 位毫秒时间戳。

```sh
python3 deploy/verify_daily_displays.py /private/tmp/echo-display-1234-abc \
  --device-id PHOTOWALL-E590 --since '2026-12-21T17:59:25+08:00' --template-id sticker_model_1 --sticker-version 0.2.5
python3 deploy/verify_daily_displays.py /private/tmp/echo-display-1234-abc \
  --device-id PHOTOWALL-E590 --since '2026-12-22T18:18:22+08:00' --template-id colorwalk_model_2
python3 deploy/verify_daily_displays.py /private/tmp/echo-display-1234-abc \
  --device-id PHOTOWALL-E590 --since '2026-12-22T12:22:09+08:00' --template-id petshare_model_1
python3 deploy/verify_daily_displays.py /private/tmp/echo-display-1234-abc \
  --device-id PHOTOWALL-E590 --since '2026-12-22T16:00:00+08:00' --template-id christmas_model_1
python3 deploy/verify_daily_displays.py /private/tmp/echo-display-1234-abc \
  --device-id PHOTOWALL-E590 --since '2026-12-22T17:00:00+08:00' --template-id traveljournal_model_1
python3 deploy/verify_daily_displays.py /private/tmp/echo-display-1234-abc \
  --device-id PHOTOWALL-E590 --since '2026-12-22T17:00:00+08:00' --template-id calendar_model_1
python3 deploy/verify_daily_displays.py /private/tmp/echo-display-1234-abc \
  --device-id PHOTOWALL-E590 --since '2026-12-22T17:00:00+08:00' --template-id dailylife_model_1
python3 deploy/verify_daily_displays.py /private/tmp/echo-display-1234-abc \
  --device-id PHOTOWALL-E590 --since '2026-12-23T12:46:06+08:00' --template-id go_model_1
```

gogo 的验收起点应在服务目录已开放本次版本之后。需核实生成任务、发布记录和 E590 的已显示回执属于同一次投屏。开发包通过通用接口直投的旧记录不能用于云端验收。

每次只检验指定模板。gogo 和三款「日常」模板还需逐个核对本次云端任务的模板版本、选片结果和成图，记录有图或兜底情况。新模板在调用、生成、发起发布、发布确认和显示回执这五个阶段都必须记录相同的模板 ID，预览下载事件通过任务 ID 关联。查到同模板更新的待显示记录或未完成的调用时，不沿用之前的成功记录。

| 模板 ID | 画面检查 |
| --- | --- |
| `traveljournal_model_1` | 旅行日记 1.0.0 要求不透明成图。核对标题、旅行照片、实际使用的槽位和屏幕，分别记录十张、少图和背景页。 |
| `calendar_model_1` | 那年今日老黄历 1.0.0 要求不透明成图。核对往年同日的年份、月份、日期、星期与照片，最多六张。无往年同日时应显示当天日期和「今天还没有找到往年同日的照片。」空页上屏无法验证有图路径。 |
| `dailylife_model_1` | 我的日常 0.5.15 要求不透明成图。核对本次云端选片和手机排版，确认屏幕与手机显示相同的照片和装饰，分别记录四张、少图和零张。 |
| `go_model_1` | 在「抽象」中点「超赞 gogo」。App 投屏历史记录显示「超赞」，服务目录标题为「gogo」，两处模板 ID 均为 `go_model_1`。核对 1.0.2 的全不透明成图、GO!、星贴、Mind in Motion 和入选头像。区分首选、替补和无头像装饰版，未完成的照片分析不能算装饰版成功。 |
| `sticker_model_1` | 镭射贴纸允许边缘透明。验收 0.2.5 时附加版本参数，逐像素核对顶部 342 像素是否与指定的 A 款红封面一致，防止误用 0.2.4 回执。 |
| `christmas_model_1` | 圣诞限定要求 1800 × 2400 的不透明 PNG。核对云端版本 1.0.0、任务、入选照片数和发布版本，再目视确认 E590 的十二月月历、照片与插画位置和手机成图一致。9 张照片、部分照片和纯插画三种情况分别记录。 |
| `petshare_model_1` | 宠物盯要求不透明成图。核对本次云端任务版本、入选数量与手机成图后，再目视确认 E590 显示相同的标题、徽标与头像。零张兜底需独立记录，不能用来证明有照片的路径已通过。 |
| `colorwalk_model_2` | 颜色验证码要求整个画布每个像素的 Alpha 均为 255。另核对同一任务的服务版本、iPhone 原生版本、成图摘要和实屏。0.4.0 记录主题色、背景、各格来源与复核结果。空库、补色和九张照片分别验收。旧版回执不能用于本版。 |

## 验收原有两套模板

省略 `--template-id` 会同时检查「色彩漫步」和「6767」。也可以指定 `colorwalk_model_1` 或 `cool_model_1` 单独验收其中一张。

```sh
python3 deploy/verify_daily_displays.py /private/tmp/echo-display-1234-abc \
  --device-id PHOTOWALL-E590 --since '2026-12-18T15:41:00+08:00'
```

## 验收结果

程序只读导出的文件，不联网，不访问系统相册。每个模板取验收起点之后最新一条记录。任务创建时间、准备画面、预览下载、发送、接收、设备显示回执必须依次对应，发布与回执版本必须逐字匹配该设备的历史记录。缓存图须为可解码、有内容的 1800 × 2400 PNG。双模板验收还会比较两张图，像素完全相同则判为失败。若有自动任务记录，还会核对是否仍在等待、已失败或已有更新的同模板任务未完成。

6767 原稿白底铺满画布。程序分别检查最上、最下、最左、最右一行或一列像素。任一边有至少 99% 的像素几乎透明（Alpha 为 0 至 8，满值 255），即使已收到设备回执也会判为失败，并指出哪条边异常。这能发现画面整体下移 236 像素、顶部透明且底部被裁切的问题。局部透明、一般抗锯齿和不透明的深色图案可通过此项检查。该规则只用于 6767。已经填成不透明黑色的边带和其他构图偏移仍需对照原稿目视核验。

仅当本次指定的模板证据齐全才输出 `PASS` 并以 0 退出。缺证据或不一致会返回非零，包括日志被轮换、使用旧任务重试、缺少缓存图的情况。程序核对的是 App 记录的硬件回执与缓存图，无法代替目视确认屏幕物理显示、选片或构图质量。

回归测试只用临时生成的数据与色块图。

```sh
python3 -m unittest discover -s deploy -p 'test_verify_daily_displays.py'
```

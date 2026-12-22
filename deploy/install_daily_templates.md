# 日常与宠物五个模板的发布与回滚

完整安装器更新现有的 `photowall-selection`，检查模板包、本机服务目录和 6767 的 iOS 合成兼容性，并用一批 4 张合成图验证模型调用权限和结果序号。真实出图、设备接收与屏幕刷新还需单独验收。

## 已有四个模板时只增加宠物盯

服务已运行色彩漫步、6767、镭射贴纸 0.2.5 和颜色验证码 0.3.3 时，使用独立增量包。它保留原路由和四个旧模板，只新增宠物盯 0.3.0 的原包、描述文件和 `backend/petshare.py`，最后替换 `backend/daily_native.py`。

```sh
python3 -B deploy/install_petshare.py pack petshare.tar.gz
python3 -B deploy/install_petshare.py verify petshare.tar.gz
```

核对传输前后的 SHA-256 后解压到新目录，用服务自己的 Python 运行包内的 `install_petshare.py verify .` 和 `install_petshare.py install .`。脚本会核对旧路由、原生模块、原有模板版本和当前任务状态。需要回滚时，用同一包内的 `install_petshare.py rollback <备份目录>`。此路径不调用外部模型，不触发投屏。

## 已有色彩漫步和 6767 时增量安装

通用增量包同时增加镭射贴纸、颜色验证码和宠物盯。选片服务已经提供原有两个模板时，先复核现有版本、网关及路由文件摘要。下列两步在本地打包并检查文件，不发起模型请求。输出文件应使用新路径。

```sh
python3 -B deploy/install_daily_extension.py pack daily-extension.tar.gz
python3 -B deploy/install_daily_extension.py verify daily-extension.tar.gz
```

将压缩包交给获准维护的服务器，校对传输前后摘要后解压到新的空目录。用服务自己的 Python 在该目录执行 `install_daily_extension.py install .`。默认基线为本次增量前的路由文件，基线不符应先确认差异。脚本备份发生变化的文件，逐项核对内容后只重启选片服务，并检查原有与新增模板。安装失败时自动恢复。需要手动恢复时用同一脚本的 `rollback` 子命令传入本次打印的备份目录。增量安装不会调用模型或触发投屏。

## 完整发布前

1. 按现有维护流程选择空闲时段，确认没有进行中的投屏或选片。使用服务自己的 Python 环境，默认项目目录为 `/opt/photowall/app`。
2. 发布目录应包含 `backend/daily_abstract.py`、`backend/daily_color_worker.py`、`backend/daily_model.py`、`backend/daily_template_routes.py`、`backend/daily_native.py`、`backend/petshare.py`，以及 `assets/templates/` 下的 `colorwalk_model_1`、`cool_model_1`、`sticker_model_1`、`colorwalk_model_2`、`petshare_model_1`。保留同目录的 `deploy/install_daily_templates.py`、`deploy/install_daily_extension.py` 和 `deploy/install_petshare.py`，三者共用原包校验。将文件相对路径与对应 SHA-256 十六进制摘要写成 `daily-template-files.json` 对象。保留原包清单列出的全部文件，包括原包内的测试文件。发布工具及其回归测试、日志和凭证不放入此清单。
3. 核对交付包来源。安装器检查清单和文件内容是否一致，校验五个原包的版本、必要素材、画布和渲染方式。安装前还会检查 Python 语法、Pillow 色彩管理、NumPy、FontTools、上海时区、Ubuntu Noto 中文字体能否加载，以及现有 `127.0.0.1:8001/healthz` 是否正常。检查失败时不会改动线上文件。
4. 确认选片服务依次加载 `/etc/photowall-staging.env` 和 `/etc/photowall-selection-model.env`，后者可以覆盖前者。模型账号和调用地址必须匹配。安装器按整行 SHA-256 摘要识别已知旧工作区的固定地址。精确匹配时，会将网关改为优先使用 `QWEN_DECISION_BASE_URL`，留空时使用 `https://dashscope.aliyuncs.com/compatible-mode/v1`。该配置由选片服务共用。凭证仅由服务器管理，勿写入发布包、命令行或验收记录。

离线回归可以从项目根目录运行。测试在临时目录中模拟依赖异常、服务响应和重启，不访问相册或外部模型。

```sh
python3 -B -m unittest discover -s deploy -p 'test_install*.py'
```

## 完整发布与回滚

在已获准维护的服务器上，从解压后的发布目录执行下列命令。安装器需要写入项目与备份目录、重启选片服务及通过 `systemd-run` 启动临时检查的权限。

```sh
/opt/photowall/venv/bin/python -B deploy/install_daily_templates.py .
```

安装器先把将被覆盖的文件复制到 `/opt/photowall/releases/daily-templates-<UTC 时间>`，用 `new-files.json` 记录新增路径，再原子替换文件。只有选片服务会重启。验收检查本机 8001 端口的健康状态和 `/api/selection/daily-template/catalog`。目录必须符合 `daily-template-v1`，五个模板各出现一次，均为 `qualified=true`、`readiness=ready`，若存在 `available` 则必须为真。版本、源包摘要、分类、渲染方式和尺寸都须与本次发布一致。

目录通过后，安装器核对服务实际加载的环境文件及顺序，用相同配置以 `photowall` 身份运行一次检查。先核对模型可见性及 6767 原包指定的模型，再使用原包 `analyze.txt` 和本地绘制的 4 张 500 × 500 色块图，发起 **1 次可能计费的真实批量分析**。响应必须覆盖整数序号 0 至 3，每个恰好一次，按序号还原对应关系后逐项校验分析结果。缺项、重号、序号越界、分析格式不合规，或模型可列出但调用返回 403，都会导致验收失败。此检查无需访问用户相册。目录读取和健康轮询不会触发该批量调用。

若文件替换、重启、目录检查或模型验证失败，安装器输出 `DAILY_TEMPLATES_ROLLBACK` 及本次备份路径，按替换的逆序恢复已有文件（含发生改动的网关），移除本次已写入的新增文件。如已替换文件，会重启原选片服务并复查 8001 健康状态，安装返回非零。若恢复也失败，请保留备份和 `new-files.json`，逐项核对。回滚范围限于本次变更的项目文件，服务器环境配置、供应商授权及已产生的模型费用需另行核对。脚本不会清空用户照片、投屏记录或任务。

安装器在发起计费识别前，会先用已安装的 6767 原包生成无用户照片的 SVG。若缺少 SVG 根元素或包含 iOS 拒绝的 `script`、`foreignObject`，本次发布会回滚。合成时将交付包内两处角度渐变转换为内嵌 PNG，保留父层的变换和裁剪。升级前已进入待渲染状态的任务也会在下载时转换，无需重新选片。此检查不替代真机 WebKit 渲染。

## 真机验收

`DAILY_TEMPLATES_CATALOG_READY` 表示本机目录和 6767 的 4 张合成图批量分析均已通过。随后仍会显示 `DISPLAY_ACCEPTANCE_PENDING`。合成图检查未覆盖真实相册的选片、后续加工和设备刷新。

复核公网目录与本机一致，待服务和手机均已更新后记录验收起点。按[真机投屏验收说明](verify_daily_displays.md)用同一账号、手机和 E590 分别新建本次更新的模板投屏，等每张刷新后再发下一张。运行 `verify_daily_displays.py` 核对各自最新任务、缓存成图和匹配的设备显示回执。脚本输出 `PASS` 后，还需目视确认实际屏幕和构图质量。

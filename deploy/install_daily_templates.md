# 十一个相册模板的发布与回滚

完整安装器更新现有的 `photowall-selection`，检查模板包、本机服务目录和 6767 的 iOS 合成兼容性，并用一批 4 张合成图验证模型调用权限和结果序号。真实出图、设备接收与屏幕刷新还需单独验收。

## 将宠物星球从 1.1.1 升级至 1.2.0

在已接入 1.1.1 且启用云端日更的测试服务上升级时，先用 `python3 -B deploy/install_petplanet.py pack petplanet-120.tgz` 生成增量包。在测试机核对 SHA-256，再解压到新的私有目录。用选片服务的 Python 在该目录依次执行以下命令。

```sh
python -B install_petplanet.py verify .
python -B install_petplanet.py preflight .
python -B install_petplanet.py install .
```

程序检查 11 款模板、相册协议和正在执行的选片与投屏。仅更新宠物星球描述及素材摘要，替换 `backend/daily_album.py` 并重启选片服务。保留主机现有路由和每日自动投屏计划。已启用自动投屏的服务使用此增量包，切勿以旧全量包覆盖日更路由。切换失败时自动恢复，手动恢复可用 `python -B install_petplanet.py rollback <本次备份目录>`。相同的增量包再次安装只做核对。

1.2.0 极繁版的 C01 按第一张展示海报中不同原片计数，允许 3 至 14 张。最高用量为 4 个主要来源、9 张相册物件和 1 件配饰。C02、C03、C04、C05 分别要求 2、2、1、0 张。景片衍生贴纸和程序绘制的装饰不会增加原片数。`photoCount` 和 `ASSET_COUNTS` 保持为 1。旧版最多接受 7 张，若新任务出现 422，请先核对模板版本、布局摘要、去重后的来源、槽位和分析完成状态。

在部署前运行 `python3 -B -m unittest deploy.test_install_petplanet` 和 `python3 -B -m unittest discover -s tests -p test_daily_album.py`。安装器检查 1.1.1 的三个文件和日更路由摘要。预检应显示 `PETPLANET_PREFLIGHT_OK 11 1.1.1 1.2.0`。检查安装后服务目录中的版本为 1.2.0，且选片和日更服务都在运行。测试机与手机的模板版本一致后才发起新任务。上屏回执与画面验收分开记录。

iPhone 使用 iOS 17 及以上版本。打包时将 `PetPlanet/` 中的全部 Swift 源码和 `Resources/petplanet_model_1--layout.json` 加入本地模块，再更新原生依赖。服务目录确认开放后，按[真机投屏验收](verify_daily_displays.md)单独验证本次 Drop。

以下旧版增量包须从各自对应的归档提交构建。宠物星球调整了共用的相册校验代码，旧版安装器仍校验当时的文件摘要。

## 从九款相册模板新增 gogo 1.0.2

从 `1f2ec56` 的九款服务升级时，运行 `python3 -B deploy/install_go_102.py pack go-102.tar.gz`。将包上传到测试机后，核对打印出的 SHA-256，在新建的私有目录中解开。使用选片服务的 Python 在该目录依次运行以下命令。

```sh
python -B install_go_102.py verify .
python -B install_go_102.py preflight .
python -B install_go_102.py install .
```

增量包只添加 gogo（`go_model_1`）的描述文件和素材摘要，更新共享的相册协议。安装器核对九款模板、服务代码和进行中的选片与投屏任务。仅在空闲时切换并重启选片服务。异常时自动恢复，手动恢复可用 `python -B install_go_102.py rollback <本次备份目录>`。用相同版本的 iPhone App 完成单独的实屏验收。旧版专用安装器只用于对应的历史服务。

## 九个相册模板中只更新颜色验证码

从 `1cd152c` 的九模板服务升级到 `colorwalk_model_2` 0.4.0 时，使用以下专用增量包。它会核对旧版 0.3.3 的文件、另八套模板的目录和共享任务状态。App 要同时更新原生渲染器、版本检查和相册扫描状态，沿用「更多主题 → 颜色 → 颜色验证码」入口。

```sh
python3 -B deploy/install_colorgrid_040.py pack colorgrid-040.tar.gz
python3 -B deploy/install_colorgrid_040.py verify colorgrid-040.tar.gz
```

在获准使用的测试服务器上核对压缩包的 SHA-256，解压到新的私有目录。进入该目录，使用服务的 Python 执行下列命令。预检或安装如提示还有任务在运行，等任务结束后重新预检。

```sh
/opt/photowall/venv/bin/python -B install_colorgrid_040.py verify .
/opt/photowall/venv/bin/python -B install_colorgrid_040.py preflight .
/opt/photowall/venv/bin/python -B install_colorgrid_040.py install .
```

安装器备份旧目录和两个后端模块，切换颜色验证码目录、`daily_native.py` 和 `daily_template_routes.py`，只重启选片服务。它不会发起 Drop 或模型请求。安装失败会尝试恢复原文件。手动恢复使用 `/opt/photowall/venv/bin/python -B install_colorgrid_040.py rollback <本次打印的备份目录>`，先确认无共享任务，且没有其他后续更新。

出现 `COLORGRID_CATALOG_READY 0.4.0 9` 后再核对 App 访问的服务目录。按[真机投屏验收说明](verify_daily_displays.md)发起一次新任务，单独验证这版的选片、成图与实屏。

## 已有六个模板时增加「日常」三款

服务已运行色彩漫步、6767、镭射贴纸、颜色验证码、宠物盯和圣诞限定时，使用六模板版本 `d4f986b` 对应的专用增量包。新模板为「日常 → 旅行日记」1.0.0、「日常 → 那年今日老黄历」1.0.0 和「日常 → 我的日常」0.5.15。旅行日记需要 iOS 18 或更高版本，另两款需要 iOS 17 或更高版本。

从九模板版本 `1cd152c` 的独立工作目录打包，输出文件需使用新路径。这一步使用颜色验证码 0.3.3 的原生服务与路由，完成后可按上节单独升级至 0.4.0。

```sh
python3 -B deploy/install_daily_three.py pack daily-three.tar.gz
python3 -B deploy/install_daily_three.py verify daily-three.tar.gz
```

将压缩包放到获准维护的服务器，核对传输前后的 SHA-256 后解压到新目录。保留包内的两个安装脚本，进入解压目录后，先验证、预检，再切换。

```sh
/opt/photowall/venv/bin/python -B install_daily_three.py verify .
/opt/photowall/venv/bin/python -B install_daily_three.py preflight .
/opt/photowall/venv/bin/python -B install_daily_three.py install .
```

脚本比对六套已发布模板的版本、原包摘要和在线目录，检查原生模块及路由的基线摘要。预检和切换前都要检查任务锁、近期的选片和投屏任务、五宠请求。若服务繁忙，待当前任务结束后重新预检。只安装三份模板描述、三份手机素材清单、`backend/daily_album.py`、`backend/dailylife/` 中的五个 Python 文件与 `slot-visibility.json`，最后切换 `backend/daily_template_routes.py`。手机端的原图、字体、插画和样例不在增量包内。现有 `daily_native.py` 保持不变。

脚本只重启选片服务，不调用付费模型或发起投屏。激活失败会恢复旧文件，重复安装只核对服务状态。手动回滚时，在同一解压目录运行 `/opt/photowall/venv/bin/python -B install_daily_three.py rollback <本次打印的备份目录>`。回滚前会检查当前任务和文件是否已有后续修改。出现 `DAILY_THREE_CATALOG_READY` 后，按[投屏验收说明](verify_daily_displays.md)逐个发起新任务，核对回执和屏幕。

## 已有五个模板时只增加圣诞限定

以下六模板打包步骤均从 `d4f986b` 的独立工作目录取材。当前九模板的路由依赖新增模块，不能打进旧的六模板包。

已运行色彩漫步、6767、镭射贴纸 0.2.5、颜色验证码 0.3.3 和宠物盯 0.3.0 的服务，优先使用以下独立增量包。它核对五个旧模板的版本和原包摘要，保留原有路由与颜色验证码的分析逻辑。圣诞限定 1.0.0 使用 `christmas_model_1`，归在「日常 → 圣诞」，使用 `ios-christmas` 渲染。增量包只安装模板描述、设计快照中的布局和 3 个 PNG、`backend/christmas.py`，最后切换 `backend/daily_native.py`。Mac 运行程序、图库、测试产物均不上传。

```sh
python3 -B deploy/install_christmas.py pack christmas.tar.gz --root /path/to/six-template-release
python3 -B deploy/install_christmas.py verify christmas.tar.gz
```

核对传输前后压缩包的 SHA-256 后解压到新目录。使用选片服务的 Python，依次在解压目录运行以下命令。

```sh
/opt/photowall/venv/bin/python -B install_christmas.py verify .
/opt/photowall/venv/bin/python -B install_christmas.py preflight .
/opt/photowall/venv/bin/python -B install_christmas.py install .
```

预检会核对路由、原生模块、五套旧模板及当前投屏任务。存在选片或发布任务时，等任务结束后再执行预检。安装器在切换前再次核对服务是否空闲，失败时恢复已写入的文件。重复安装相同版本只核对服务状态。需要手动恢复时，在同一解压目录运行 `install_christmas.py rollback <本次打印的备份目录>`，脚本会先核对文件未被后续更新。此路径不调用计费模型，也不发起 Drop。看到 `CHRISTMAS_CATALOG_READY` 后仍需按文末步骤单独验收真机。

## 已有四个模板时只增加宠物盯

服务已运行色彩漫步、6767、镭射贴纸 0.2.5 和颜色验证码 0.3.3 时，使用独立增量包。它保留原路由和四个旧模板，只新增宠物盯 0.3.0 的原包、描述文件和 `backend/petshare.py`，最后替换 `backend/daily_native.py`。

```sh
python3 -B deploy/install_petshare.py pack petshare.tar.gz --root /path/to/five-template-release
python3 -B deploy/install_petshare.py verify petshare.tar.gz
```

把示例路径换为原五模板版本 `2f41951` 的独立工作目录。六模板版本的原生服务依赖圣诞模块，旧打包器会拒绝将其装入仅含宠物盯的包。也可以离线核对此前发布的宠物盯 0.3.0 原始增量包。核对传输前后的 SHA-256 后解压到新目录，用服务自己的 Python 运行包内的 `install_petshare.py verify .` 和 `install_petshare.py install .`。脚本会核对旧路由、原生模块、原有模板版本和当前任务状态。需要回滚时，用同一包内的 `install_petshare.py rollback <备份目录>`。此路径不调用外部模型，不触发投屏。

## 已有色彩漫步和 6767 时增量安装

从六模板版本 `d4f986b` 的独立工作目录取材。通用增量包同时增加镭射贴纸、颜色验证码、宠物盯和圣诞限定。选片服务已经提供原有两个模板时，先复核现有版本、网关及路由文件摘要。下列两步在本地打包并检查文件，不发起模型请求。输出文件应使用新路径。

```sh
python3 -B deploy/install_daily_extension.py pack daily-extension.tar.gz --root /path/to/six-template-release
python3 -B deploy/install_daily_extension.py verify daily-extension.tar.gz
```

将压缩包交给获准维护的服务器，校对传输前后摘要后解压到新的空目录。用服务自己的 Python 在该目录执行 `install_daily_extension.py install .`。默认基线为本次增量前的路由文件，基线不符应先确认差异。脚本备份发生变化的文件，逐项核对内容后只重启选片服务，并检查原有与新增模板。安装失败时自动恢复。需要手动恢复时用同一脚本的 `rollback` 子命令传入本次打印的备份目录。增量安装不会调用模型或触发投屏。

## 完整发布前

完整包保留独立服务路由。已启用每日自动投屏调度的服务请使用适用的增量安装器，避免覆盖已有调度逻辑。

1. 按现有维护流程选择空闲时段，确认没有进行中的投屏或选片。使用服务自己的 Python 环境，默认项目目录为 `/opt/photowall/app`。
2. 发布目录应包含 `backend/daily_abstract.py`、`backend/daily_color_worker.py`、`backend/daily_model.py`、`backend/daily_template_routes.py`、`backend/daily_native.py`、`backend/petshare.py`、`backend/christmas.py`、`backend/daily_album.py` 和 `backend/dailylife/` 下的五个 Python 文件及 `slot-visibility.json`，以及 `assets/templates/` 下的 `colorwalk_model_1`、`cool_model_1`、`sticker_model_1`、`colorwalk_model_2`、`petshare_model_1`、`christmas_model_1`、`traveljournal_model_1`、`calendar_model_1`、`dailylife_model_1`、`go_model_1`、`petplanet_model_1`。保留同目录的 `deploy/install_daily_templates.py`、`deploy/install_daily_extension.py`、`deploy/install_petshare.py`、`deploy/install_christmas.py`、`deploy/install_daily_three.py`、`deploy/install_go_102.py` 和 `deploy/install_petplanet.py`，七者共用原包校验。将文件相对路径与对应 SHA-256 十六进制摘要写成 `daily-template-files.json` 对象。前五套模板按原清单保留完整文件。圣诞限定只列入 `template.json` 及 `package/运行材料/设计快照/` 下的 `layout.json`、`calendar-1259-4821.png`、`year-2026.png` 和 `foreground-sticker.png`。日常三款、gogo 和宠物星球只列入各自的 `template.json` 和 `package/manifest.json`，画面素材、字体及许可随手机 App 分发。发布工具及其回归测试、日志和凭证不放入此清单。
3. 核对交付包来源。安装器检查清单和文件内容是否一致，校验十一个原包的版本、必要素材、画布和渲染方式。安装前还会检查 Python 语法、Pillow 色彩管理、NumPy、FontTools、上海时区、Ubuntu Noto 中文字体能否加载，以及现有 `127.0.0.1:8001/healthz` 是否正常。检查失败时不会改动线上文件。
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

安装器先把将被覆盖的文件复制到 `/opt/photowall/releases/daily-templates-<UTC 时间>`，用 `new-files.json` 记录新增路径，先写入素材和依赖，再依次切换原生模块、路由及有变化的网关。每个文件原子替换，全部回读比对后才重启。只有选片服务会重启。验收检查本机 8001 端口的健康状态和 `/api/selection/daily-template/catalog`。目录必须符合 `daily-template-v1`，十一个模板各出现一次，均为 `qualified=true`、`readiness=ready`，若存在 `available` 则必须为真。版本、源包摘要、分类、渲染方式和尺寸都须与本次发布一致。

目录通过后，安装器核对服务实际加载的环境文件及顺序，用相同配置以 `photowall` 身份运行一次检查。先核对模型可见性及 6767 原包指定的模型，再使用原包 `analyze.txt` 和本地绘制的 4 张 500 × 500 色块图，发起 **1 次可能计费的真实批量分析**。响应必须覆盖整数序号 0 至 3，每个恰好一次，按序号还原对应关系后逐项校验分析结果。缺项、重号、序号越界、分析格式不合规，或模型可列出但调用返回 403，都会导致验收失败。此检查无需访问用户相册。目录读取和健康轮询不会触发该批量调用。

若文件替换、重启、目录检查或模型验证失败，安装器输出 `DAILY_TEMPLATES_ROLLBACK` 及本次备份路径，按替换的逆序恢复已有文件（含发生改动的网关），移除本次已写入的新增文件。如已替换文件，会重启原选片服务并复查 8001 健康状态，安装返回非零。若恢复也失败，请保留备份和 `new-files.json`，逐项核对。回滚范围限于本次变更的项目文件，服务器环境配置、供应商授权及已产生的模型费用需另行核对。脚本不会清空用户照片、投屏记录或任务。

安装器在发起计费识别前，会先用已安装的 6767 原包生成无用户照片的 SVG。若缺少 SVG 根元素或包含 iOS 拒绝的 `script`、`foreignObject`，本次发布会回滚。合成时将交付包内两处角度渐变转换为内嵌 PNG，保留父层的变换和裁剪。升级前已进入待渲染状态的任务也会在下载时转换，无需重新选片。此检查不替代真机 WebKit 渲染。

## 真机验收

`DAILY_TEMPLATES_CATALOG_READY` 表示本机目录和 6767 的 4 张合成图批量分析均已通过。随后仍会显示 `DISPLAY_ACCEPTANCE_PENDING`。合成图检查未覆盖真实相册的选片、后续加工和设备刷新。

复核公网目录与本机一致，待服务和手机均已更新后记录验收起点。按[真机投屏验收说明](verify_daily_displays.md)用同一账号、手机和 E590 分别新建本次更新的模板投屏，等每张刷新后再发下一张。运行 `verify_daily_displays.py` 核对各自最新任务、缓存成图和匹配的设备显示回执。圣诞限定使用 `--template-id christmas_model_1`，核对新任务、发布版本和 E590 显示回执。脚本输出 `PASS` 后，还需目视确认实际屏幕和构图质量。

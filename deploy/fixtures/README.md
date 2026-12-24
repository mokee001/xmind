# 旧版安装器的离线测试材料

这些文件只供 `deploy/test_install_*.py` 在临时目录中还原历史服务。安装器不导入这些材料，服务文件清单和增量包也不包含它们。测试使用真实版本的摘要，模拟服务重启和本机 HTTP 响应，不访问相册、模型或设备。

| 材料 | 来源和核对依据 |
| --- | --- |
| `native-four.py.gz` | 四模板发布包内的 `backend/daily_native.py`，与 `install_petshare.BASELINE` 一致 |
| `native-five.py.gz` | 宠物盯 0.3.0 增量包内的原生模块，与 `install_petshare.FIVE_NATIVE` 和 `install_christmas.BASELINE` 一致 |
| `petshare-030-install_*.py.gz` | 同一宠物盯增量包的两个原始安装脚本，与发布时的模块和素材重建清单后，须命中 `install_petshare.LEGACY_INDEX` |
| `routes-six.py.gz` | 四、五、六模板共用的 `backend/daily_template_routes.py`，与宠物盯、圣诞限定及日常三款旧安装器的 `ROUTE_HASH` 一致 |
| `native-six.py.gz` | 六模板和九模板 0.3.3 共用的原生模块，与 `install_daily_three.NATIVE_HASH` 一致 |
| `routes-six-040.py.gz` | 仅用于六模板 0.4.0 组合包。在六模板路由上应用 0.4.0 的六处路由改动后，原文 SHA-256 与原六模板 0.4.0 代码中锁定的 `89ac678c01e235136574ad6d80d10558ed9002c54113e43ffcf5606f3278e428` 一致。包含空图库同步标记，不依赖 `daily_album` |
| `routes-nine-033.py.gz` | 九模板版本 `1cd152c` 的路由，与颜色验证码 0.4.0 增量安装器的 0.3.3 路由摘要一致 |
| `colorwalk-033.json` | 同一九模板版本的 `assets/templates/colorwalk_model_2/template.json`，按旧安装器核对版本和原包 SHA-256 |

压缩文件仅使用 gzip 压缩原始字节，时间戳为零。可用 `gzip -dc <文件> | shasum -a 256` 复核原文摘要。旧版服务的路由和原生模块有各自对应的依赖，更新当前模板时请保留历史快照及原有校验值。

`album-nine-040.py.gz` 是 1f2ec56 的九款模板相册协议，供 GO 增量安装和旧安装器回归测试使用。

`album-ten-102.py.gz` 和 `routes-ten-102.py.gz` 来自 GO 1.0.2 验收归档，分别与 `install_go_102.PINS` 中的相册模块和 `install_go_102.BASELINE` 中的十款模板路由摘要一致。它们仅用于离线重建旧测试环境。

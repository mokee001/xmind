# 固定素材与来源

画板来源：https://www.figma.com/design/U1lnAG01aDMkkZUMprao6W/?node-id=27-19
冻结读取与源数据摘要见design-source.json；不在打包时读取新版本。原始示例照片未包含或用于生成。

原来的星形/随机图案已取消。固定设计由fixed-design.json和原生文字渲染表达：白底、档案页眉、编号、标题/日期区域及页脚；实际程序读取该JSON。随机槽位家族在config.json中。没有包外背景图或预抠图片。

字体来自符合要求Mac的系统字体，不重新分发系统字体文件。Apple Vision模型是操作系统能力，不在ZIP中分发私有权重；实际调用类名和revision随运行记录。

municipalities.json为公开geoBoundaries CHN ADM1文件的四直辖市子集，原版代表2019年边界，提交9469f09，来源元数据标注Public Domain。保留geoBoundaries / William & Mary geoLab署名。
源文件SHA256：3a00467a0db9b4136facb5f2f3d0edbfd96adb15651cfdf63991da9281030e85。
公开API与署名说明：https://www.geoboundaries.org/api.html
源文件：https://github.com/wmgeolab/geoBoundaries/blob/9469f09/releaseData/gbOpen/CHN/ADM1/geoBoundaries-CHN-ADM1.geojson

Vision分类与显著性API文档：
- https://developer.apple.com/documentation/vision/vnclassifyimagerequest
- https://developer.apple.com/documentation/vision/cropping-images-using-saliency

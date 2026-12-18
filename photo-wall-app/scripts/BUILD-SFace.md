# Reproduce the iOS SFace export

Use macOS with Python 3.12 and Xcode. Work in a temporary folder containing
`convert_sface.py` and `requirements-sface.txt`. The converter validates the
official ONNX SHA-256 before loading any graph. No photo inputs are needed.

```sh
python3.12 -m venv .venv
.venv/bin/python -m pip install -r requirements-sface.txt
curl -fL --retry 2 -o face_recognition_sface_2021dec.onnx 'https://media.githubusercontent.com/media/opencv/opencv_zoo/main/models/face_recognition_sface/face_recognition_sface_2021dec.onnx'
.venv/bin/python convert_sface.py > validation.json
mkdir -p compiled
xcrun coremlcompiler compile SFace.mlmodel compiled
shasum -a 256 SFace.mlmodel
```

For an optional FP32 control, use
`.venv/bin/python convert_sface.py --fp32 --output SFace_reference.mlmodel > FP32-validation.json`.
The check runs ONNX Runtime CPU and Core ML CPU on 12 identical synthetic
RGB arrays. It validates the numerical conversion only. Identity-matching
quality and differences between execution units require separate evaluation.

Package the converted model with SFace-LICENSE.txt and SFace-NOTICE.txt. Do not
package the original ONNX, Python environment or reference model.

## iOS integration

Feed an upright, five-point aligned 112×112 image, using a BGRA pixel buffer
with its actual pixel bytes in BGRA order. Core ML maps this to RGB for
`image`. The network already performs the original pixel normalization.
Read `embedding` as 128 Float32 numbers and L2-normalize the vector.
Discard non-finite and zero-norm outputs. Version the cache independently
of the previous generic image features and never compare different models.

The [OpenCV reference implementation](https://github.com/opencv/opencv/blob/4.x/modules/objdetect/src/face_recognize.cpp)
uses image coordinates with a top-left origin. Fit a similarity transform
from the image-left eye, image-right eye, nose tip, image-left mouth corner
and image-right mouth corner to the following destination points, respectively.

```
38.2946  51.6963
73.5318  51.5014
56.0252  71.7366
41.5493  92.3655
70.7299  92.2041
```

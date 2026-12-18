"""Rebuild a local Core ML SFace model from the pinned OpenCV Zoo ONNX export.

This is a format and weight-precision conversion of Apache-2.0 SFace, not a
retrained model. Read SFace-NOTICE.txt, and distribute LICENSE with the model.
Run in an isolated macOS Python 3.12 environment with requirements-sface.txt.
No image files, app data or network services are accessed by this converter.
"""
import argparse
import hashlib
import json
from pathlib import Path

import coremltools as ct
import numpy as np
import onnx
from coremltools.models import datatypes
from coremltools.models.neural_network import NeuralNetworkBuilder

SOURCE = 'face_recognition_sface_2021dec.onnx'
SOURCE_SHA256 = '0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79'
URL = 'https://media.githubusercontent.com/media/opencv/opencv_zoo/main/models/face_recognition_sface/' + SOURCE


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def build(source, output, *, half):
    if sha256(source) != SOURCE_SHA256:
        raise ValueError('Expected the official OpenCV Zoo FP32 SFace December 2021 file')
    graph = onnx.load(str(source)).graph
    weights = {x.name: onnx.numpy_helper.to_array(x) for x in graph.initializer}
    builder = NeuralNetworkBuilder([('image', datatypes.Array(3, 112, 112))],
                                   [('embedding', datatypes.Array(128))],
                                   use_float_arraytype=True)
    # ONNX begins with (RGB - 127.5) * 0.0078125. Core ML applies this once.
    sub, mul = graph.node[:2]
    assert sub.op_type == 'Sub' and mul.op_type == 'Mul'
    scale = weights[mul.input[1]].item()
    bias = -weights[sub.input[1]].item() * scale
    builder.set_pre_processing_parameters(image_input_names=['image'], is_bgr=False,
        image_scale=scale, red_bias=bias, green_bias=bias, blue_bias=bias)
    current, blob = mul.output[0], 'image'
    for position, node in enumerate(graph.node[2:], start=2):
        assert len(node.output) == 1 and node.input[0] == current
        current = node.output[0]
        attrs = {attr.name: onnx.helper.get_attribute_value(attr) for attr in node.attribute}
        values = [weights[key] for key in node.input[1:]]
        out = 'embedding' if current == graph.output[0].name else current
        common = dict(name=node.name, input_name=blob, output_name=out)
        if node.op_type == 'Conv':
            weight, = values
            n, c, h, w = weight.shape
            offset = None
            if half:
                # Fold the following inference-only batch norm into each Conv
                # in FP32, then round the resulting pair of weights/bias once.
                norm = graph.node[position + 1]
                assert norm.op_type == 'BatchNormalization' and norm.input[0] == current
                eps = next(a.f for a in norm.attribute if a.name == 'epsilon')
                gamma, beta, mean, variance = (weights[key] for key in norm.input[1:])
                factor = gamma / np.sqrt(variance + eps)
                weight = weight * factor[:, None, None, None]
                offset = beta - mean * factor
            top, left, bottom, right = attrs['pads']
            builder.add_convolution(**common, kernel_channels=c, output_channels=n, height=h, width=w,
                stride_height=attrs['strides'][0], stride_width=attrs['strides'][1],
                groups=attrs['group'], dilation_factors=attrs['dilations'],
                border_mode='valid', padding_top=top, padding_bottom=bottom,
                padding_left=left, padding_right=right,
                W=weight.transpose(2, 3, 1, 0), b=offset, has_bias=offset is not None)
        elif node.op_type == 'BatchNormalization':
            if half and graph.node[position - 1].op_type == 'Conv':
                continue
            gamma, beta, mean, variance = values
            builder.add_batchnorm(**common, channels=gamma.size, gamma=gamma, beta=beta,
                mean=mean, variance=variance, epsilon=attrs['epsilon'])
        elif node.op_type == 'PRelu':
            builder.add_activation(**common, non_linearity='PRELU', params=values[0].reshape(-1))
        elif node.op_type == 'Dropout':
            continue  # Identity for inference.
        elif node.op_type == 'Flatten':
            builder.add_flatten(**common, mode=0)  # Channel-major NCHW.
        elif node.op_type == 'Gemm':
            assert attrs == {'alpha': 1., 'beta': 1., 'transA': 0, 'transB': 1}
            weight, offset = values
            builder.add_inner_product(**common, W=weight, b=offset,
                input_channels=weight.shape[1], output_channels=weight.shape[0], has_bias=True)
        else:
            raise ValueError('Unexpected operator ' + node.op_type)
        blob = out
    assert blob == 'embedding'
    spec = builder.spec
    # FP16 storage for convolution and dense kernels. Keep small, more sensitive
    # normalization and activation parameters at original precision.
    if half:
        for layer in spec.neuralNetwork.layers:
            kind = layer.WhichOneof('layer')
            if kind in ('convolution', 'innerProduct'):
                op = getattr(layer, kind)
                for param in ([op.weights, op.bias] if op.hasBias else [op.weights]):
                    data = np.asarray(param.floatValue, dtype='<f2')
                    assert np.isfinite(data).all()
                    param.ClearField('floatValue')
                    param.float16Value = data.tobytes()
    spec.specificationVersion = 4  # Float32 array output, iOS 13+, no custom ops.
    meta = spec.description.metadata
    meta.shortDescription = 'OpenCV Zoo SFace, aligned RGB 112x112 to a 128-component face descriptor.'
    meta.author = 'SFace by Yaoyao Zhong, ONNX conversion by Chengrui Wang, distributed by OpenCV Zoo'
    meta.license = 'Apache-2.0 (see LICENSE and SFace-NOTICE.txt)'
    meta.versionString = '2021dec-coreml-' + ('fp16' if half else 'fp32')
    meta.userDefined['source_sha256'] = SOURCE_SHA256
    meta.userDefined['source_url'] = URL
    meta.userDefined['conversion'] = 'Core ML conversion, integrated pixel preprocessing, inference-only dropout removed, ' + ('batch normalization folded into convolutions, FP16 kernels and biases' if half else 'FP32 kernels')
    spec.description.input[0].shortDescription = 'Five-point aligned upright RGB crop, 112 by 112 pixels. Raw 8-bit channels.'
    spec.description.output[0].shortDescription = '128 Float32 values. L2 normalize before cosine comparison.'
    output.write_bytes(spec.SerializeToString(deterministic=True))


def inputs():
    # Independent RGB patterns detect swaps, transposed axes, incorrect padding,
    # and double normalization. These are synthetic arrays, not photo samples.
    y, x = np.indices((112, 112))
    rng = np.random.default_rng(20261217)
    yield np.zeros((112, 112, 3), dtype=np.uint8)
    yield np.full((112, 112, 3), 255, dtype=np.uint8)
    yield np.stack((x * 2, y * 2, (x + 3*y) % 256), axis=-1).astype(np.uint8)
    yield np.stack(((x//7 % 2)*255, (y//11 % 2)*191, ((x+y)//3 % 2)*103), axis=-1).astype(np.uint8)
    for _ in range(8):
        yield rng.integers(0, 256, (112, 112, 3), dtype=np.uint8)


def validate(source, output, *, half):
    import onnxruntime as ort
    from PIL import Image
    options = ort.SessionOptions()
    options.log_severity_level = 3
    session = ort.InferenceSession(str(source), sess_options=options, providers=['CPUExecutionProvider'])
    ml = ct.models.MLModel(str(output), compute_units=ct.ComputeUnit.CPU_ONLY)
    rows = []
    for arr in inputs():
        original, = session.run(['fc1'], {'data': arr.transpose(2, 0, 1)[None].astype(np.float32)})
        expected = original.astype(np.float64).reshape(128)
        observed = ml.predict({'image': Image.fromarray(arr)})['embedding']
        assert observed.shape == (128,) and observed.dtype == np.float32
        actual = observed.astype(np.float64)
        cosine = np.dot(expected, actual) / (np.linalg.norm(expected)*np.linalg.norm(actual))
        rel = np.linalg.norm(expected-actual) / np.linalg.norm(expected)
        rows.append(dict(cosine=float(cosine), relative_l2=float(rel), max_abs=float(max(abs(expected-actual)))))
    report = {'input_sha256':sha256(source), 'output_sha256':sha256(output), 'output_bytes':output.stat().st_size,
              'vectors':len(rows), 'min_cosine':min(x['cosine'] for x in rows),
              'max_relative_l2':max(x['relative_l2'] for x in rows), 'details':rows}
    print(json.dumps(report, indent=2))
    if not (report['min_cosine'] > (0.9999 if half else 0.999999) and
            report['max_relative_l2'] < (0.015 if half else 0.001)):
        raise RuntimeError('Core ML and ONNX output mismatch')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, default=Path(SOURCE))
    parser.add_argument('--output', type=Path, default=Path('SFace.mlmodel'))
    parser.add_argument('--fp32', action='store_true')
    args = parser.parse_args()
    build(args.source, args.output, half=not args.fp32)
    validate(args.source, args.output, half=not args.fp32)

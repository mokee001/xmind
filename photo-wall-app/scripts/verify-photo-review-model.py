"""Compare converted Core ML output to the original frozen TensorFlow graph."""
import json
from pathlib import Path
import sys
import numpy as np
from PIL import Image
import tensorflow as tf
import coremltools as ct

source = Path('/private/tmp/echo-photo-model-source/mobilenet_v2_140_224/frozen_graph.pb')
graph = tf.compat.v1.GraphDef(); graph.ParseFromString(source.read_bytes())
wrapped = tf.compat.v1.wrap_function(lambda: tf.import_graph_def(graph, name=''), [])
original = wrapped.prune(wrapped.graph.get_tensor_by_name('self:0'),wrapped.graph.get_tensor_by_name('sequential/prediction/Softmax:0'))
model = ct.models.MLModel('modules/local-photo-curation/ios/Resources/PhotoReview.mlmodel',compute_units=ct.ComputeUnit.CPU_ONLY)
labels = ['drawings','hentai','neutral','porn','sexy']
report=[]
for path in sys.argv[1:]:
    image=Image.open(path).convert('RGB').resize((224,224))
    expected=original(tf.constant(np.asarray(image,dtype=np.float32)[None]/255)).numpy()[0]
    prediction=model.predict({'self':image})
    scores=next(v for v in prediction.values() if isinstance(v,dict))
    actual=np.array([scores[label] for label in labels])
    error=float(np.max(np.abs(expected-actual)))
    assert error < 0.002, (path,error)
    report.append({'fixture':Path(path).name,'max_absolute_error':error,'prediction':prediction['classLabel']})
print(json.dumps(report,indent=2))

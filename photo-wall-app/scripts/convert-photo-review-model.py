"""Reproducible offline model conversion; never handles user photo-library data.
Run with TF_USE_LEGACY_KERAS=1 and coremltools 8.3 / TF + tf-keras 2.16.
"""
import hashlib
import json
from pathlib import Path
import sys
import tensorflow as tf
import coremltools as ct

source, output = map(Path, sys.argv[1:3])
graph = tf.compat.v1.GraphDef()
graph.ParseFromString(source.read_bytes())
wrapped = tf.compat.v1.wrap_function(lambda: tf.import_graph_def(graph, name=''), [])
model = wrapped.prune(wrapped.graph.get_tensor_by_name('self:0'),
    wrapped.graph.get_tensor_by_name('sequential/prediction/Softmax:0'))
labels = ['drawings', 'hentai', 'neutral', 'porn', 'sexy']
converted = ct.convert([model], source='tensorflow', convert_to='neuralnetwork',
    minimum_deployment_target=ct.target.iOS14,
    inputs=[ct.ImageType(name='self', shape=(1,224,224,3), scale=1/255.0, color_layout=ct.colorlayout.RGB)],
    classifier_config=ct.ClassifierConfig(labels, predicted_feature_name='classLabel'))
converted.author = 'The nsfw_model Developers; Core ML conversion by EchO'
converted.license = 'MIT; see PhotoReview-LICENSE.txt'
converted.short_description = 'Offline upload review. Not a guarantee of absence of sensitive content.'
output.parent.mkdir(parents=True, exist_ok=True)
converted.save(str(output))
manifest = {'source':'https://github.com/GantMan/nsfw_model/releases/tag/1.2.0',
    'source_sha256':hashlib.sha256(source.read_bytes()).hexdigest(),
    'coreml_sha256':hashlib.sha256(output.read_bytes()).hexdigest(),
    'labels':labels,'input':'RGB224 scaleFill /255','policy':'apple-photo-review-v1',
    'versions':{'tensorflow':tf.__version__,'coremltools':ct.__version__}}
output.with_suffix('.json').write_text(json.dumps(manifest,indent=2)+'\n')
print(json.dumps(manifest,indent=2))

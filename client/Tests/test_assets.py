import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location('sync_assets', Path(__file__).resolve().parents[1] / 'Scripts/sync_assets.py')
assets = importlib.util.module_from_spec(spec)
spec.loader.exec_module(assets)


class AcceptedAssetTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.source = self.root / 'animations(T10-video)'
        self.source.mkdir()
        self.geometry = self.root / 'verification/T11/video_batch/geometry.json'
        self.geometry.parent.mkdir(parents=True)
        rows, placements = [], []
        for index in range(1, 29):
            shot = f'S{index:02}'
            file = self.source / f'{shot}.mov'
            file.write_bytes(shot.encode())
            rows.append(dict(shot=shot, file=file.name, input_sha256='input-' + shot,
                             output_sha256=assets.digest(file), contains_alpha=True, decoded_frame_count=1,
                             frame_count=1, name=shot, stage='test', source_size=[100, 100], output_duration_s=1))
            placements.append(dict(shot=shot, input_sha256='input-' + shot, source_foot_px=[50, 90],
                                   source_scale_to_points=1, geometry_status='reference'))
        (self.source / 'manifest.json').write_text(json.dumps(dict(asset_version='test', shots=rows)))
        (self.source / 'acceptance.json').write_text(json.dumps(dict(status='user_accepted', shots=rows)))
        self.geometry.write_text(json.dumps(dict(shots=placements)))

    def test_complete_accepted_batch(self):
        self.assertEqual(len(assets.collect(self.root)[1]['shots']), 28)

    def test_reject_modified_video(self):
        (self.source / 'S03.mov').write_bytes(b'changed')
        with self.assertRaisesRegex(AssertionError, '素材已改变'):
            assets.collect(self.root)

    def test_reject_stale_geometry(self):
        value = json.loads(self.geometry.read_text())
        value['shots'][2]['input_sha256'] = 'old'
        self.geometry.write_text(json.dumps(value))
        with self.assertRaisesRegex(AssertionError, '几何数据'):
            assets.collect(self.root)

    def test_reject_duplicate_shot(self):
        path = self.source / 'acceptance.json'
        value = json.loads(path.read_text())
        value['shots'][0] = value['shots'][1]
        path.write_text(json.dumps(value))
        with self.assertRaisesRegex(AssertionError, '重复'):
            assets.collect(self.root)


if __name__ == '__main__':
    unittest.main()

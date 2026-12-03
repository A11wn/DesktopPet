#!/usr/bin/env python3
"""Validate the accepted master assets, then copy them into a build bundle."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil

ROOT = Path(__file__).resolve().parents[2]


def digest(path):
    with path.open('rb') as stream:
        return hashlib.sha256(stream.read()).hexdigest()


def collect(root=ROOT):
    source = root / 'animations(T10-video)'
    manifest = json.loads((source / 'manifest.json').read_text())
    acceptance = json.loads((source / 'acceptance.json').read_text())
    geometry = json.loads((root / 'verification/T11/video_batch/geometry.json').read_text())
    expected = {f'S{i:02}' for i in range(1, 29)}
    assert acceptance['status'] == 'user_accepted', '素材尚未验收'
    tables = [manifest['shots'], acceptance['shots'], geometry['shots']]
    for rows in tables:
        assert len(rows) == 28 and {r['shot'] for r in rows} == expected, '28镜清单不完整或重复'
    accepted = {r['shot']: r for r in acceptance['shots']}
    geometries = {r['shot']: r for r in geometry['shots']}
    catalog = []
    for row in manifest['shots']:
        shot = row['shot']
        decision, placement = accepted[shot], geometries[shot]
        assert row['file'] == decision['file'] == f'{shot}.mov', f'{shot}: 文件名不一致'
        assert row['input_sha256'] == decision['input_sha256'] == placement['input_sha256'], f'{shot}: 几何数据未绑定当前输入'
        assert digest(source / row['file']) == row['output_sha256'] == decision['output_sha256'], f'{shot}: 素材已改变，需重新验收'
        assert row['contains_alpha'] and row['decoded_frame_count'] == row['frame_count'], f'{shot}: 透明或帧数核验缺失'
        catalog.append(dict(id=shot, file=row['file'], name=row['name'], stage=row['stage'],
                            sha256=row['output_sha256'], size=row['source_size'],
                            foot=placement['source_foot_px'], scale=placement['source_scale_to_points'],
                            geometryStatus=placement['geometry_status'], duration=row['output_duration_s']))
    return source, dict(version=manifest['asset_version'], shots=catalog)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--destination', type=Path)
    args = parser.parse_args()
    source, catalog = collect()
    if args.destination:
        args.destination.mkdir(parents=True, exist_ok=True)
        for row in catalog['shots']:
            target = args.destination / row['file']
            if not target.exists() or digest(target) != row['sha256']:
                shutil.copy2(source / row['file'], target)
        (args.destination / 'catalog.json').write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + '\n')
    print(f"PASS: {len(catalog['shots'])} accepted movies, hashes and geometry bindings match")


if __name__ == '__main__':
    main()

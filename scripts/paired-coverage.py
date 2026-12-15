"""Verify stored PCM and find motion samples covered by real audio blocks on the host time axis."""
import argparse
from array import array
from bisect import bisect_right
import json
import math
from pathlib import Path
import struct
import sys


def pcm_stats(path, with_samples=False):
    """Read packed float32 LPCM from a Core Audio Format file written by the recorder."""
    b = path.read_bytes()
    if b[:8] != b'caff\0\1\0\0':
        raise ValueError("Invalid CAF header")
    pos = 8
    desc = payload = None
    while pos + 12 <= len(b):
        tag, size = struct.unpack_from('>4sq', b, pos)
        pos += 12
        if size == -1 and tag == b'data':
            size = len(b) - pos
        if size < 0 or pos + size > len(b):
            raise ValueError("Invalid CAF chunk")
        if tag == b'desc':
            desc = struct.unpack_from('>d4s5I', b, pos)
        elif tag == b'data':
            if size < 4:
                raise ValueError("Invalid CAF data size")
            payload = b[pos + 4:pos + size]
        pos += size
    if desc is None or payload is None:
        raise ValueError("Missing CAF format or data")
    rate, codec, flags, packet, per_packet, channels, bits = desc
    if codec != b'lpcm' or not flags & 1 or bits != 32 or channels < 1 or packet != channels * 4 or per_packet != 1:
        raise ValueError("Unsupported PCM format")
    values = array('f')
    values.frombytes(payload)
    if bool(flags & 2) != (sys.byteorder == 'little'):
        values.byteswap()
    if len(values) % channels or not all(math.isfinite(x) for x in values):
        raise ValueError("Invalid PCM samples")
    stats = {'frames': len(values)//channels, 'channels': channels, 'rate': rate,
            'nonzero_samples_per_channel': [sum(x != 0 for x in values[ch::channels]) for ch in range(channels)]}
    return (stats, values) if with_samples else stats


def intervals(blocks):
    merged = []
    for start, end in sorted(blocks):
        if not (math.isfinite(start) and math.isfinite(end) and end > start):
            raise ValueError("Invalid time interval")
        if merged and start <= merged[-1][1] + 1e-8:
            merged[-1] = (merged[-1][0], max(merged[-1][1], end))
        else:
            merged.append((start, end))
    return merged


def coverage(samples, spans):
    starts = [a for a, _ in spans]
    covered = []
    for t in samples:
        index = bisect_right(starts, t) - 1
        if index >= 0 and t < spans[index][1]:
            covered.append(t)
    return covered


def read_lines(path):
    return [json.loads(line) for line in path.read_text().splitlines()]


def analyze(folder):
    summary = json.loads((folder/'capture.json').read_text())
    motion = read_lines(folder/'motion.ndjson')
    if summary['motion']['frames'] != len(motion):
        raise ValueError("Motion count mismatch")
    sides = {k: [] for k in ('left','right','unknown')}
    for m in motion:
        t = m['timestamp']
        if not math.isfinite(t):
            raise ValueError("Invalid motion timestamp")
        sides[{1:'left',2:'right'}.get(m['location'],'unknown')].append(t)
    for name, values in sides.items():
        if len(values) != summary[name + 'Motion'] or any(b <= a for a,b in zip(values,values[1:])):
            raise ValueError("Motion count or clock mismatch")
    tracks = []
    for i, frames in enumerate(summary['audioFrameCounts'], 1):
        track = {'input_index':i,'physical_microphone_side':None,'recording_error':summary['audioErrors'][i-1]}
        blocks = read_lines(folder/f'mic-{i}.ndjson')
        if frames == 0 and not blocks:
            tracks.append({**track, 'frames':0})
            continue
        stats, samples = pcm_stats(folder/f'mic-{i}.caf', with_samples=True)
        active_blocks = []
        cursor = 0
        for row in blocks:
            if (row['fileFrame'] != cursor or row['frames'] < 1 or row['rate'] != stats['rate']
                    or row['channels'] != stats['channels']):
                raise ValueError("Audio block does not match recorded PCM")
            end = cursor + row['frames']
            if any(samples[cursor*stats['channels']:end*stats['channels']]):
                active_blocks.append((row['hostStart'], row['hostStart'] + row['frames'] / row['rate']))
            cursor = end
        if cursor != stats['frames'] or cursor != frames:
            raise ValueError("PCM file length differs from capture log")
        spans = intervals((r['hostStart'],r['hostStart']+r['frames']/r['rate']) for r in blocks)
        matches = {side:coverage(ts,spans) for side,ts in sides.items()}
        # Use adjacent motion samples and clip each interval to actual audio spans. Long gaps and
        # time between opposite-side runs do not contribute to the result.
        active = intervals(active_blocks)
        pair_seconds = {}
        active_seconds = {}
        for side, ts in sides.items():
            good = [(a,b) for a,b in zip(ts,ts[1:]) if 0 < b-a <= .03]
            pair_seconds[side] = sum(max(0, min(b,y)-max(a,x)) for a,b in good for x,y in spans if y>a and x<b)
            active_seconds[side] = sum(max(0, min(b,y)-max(a,x)) for a,b in good for x,y in active if y>a and x<b)
        tracks.append({**track, **stats, 'audio_blocks':len(blocks),
                       'recorded_audio_seconds':frames/stats['rate'],
                       'overlapping_motion_samples':{k:len(v) for k,v in matches.items()},
                       'joint_coverage_seconds_by_motion_side':pair_seconds,
                       'joint_seconds_with_nonzero_audio_blocks_by_motion_side':active_seconds})
    return {'motion_samples_by_side':{s:len(t) for s,t in sides.items()}, 'audio_tracks':tracks,
            'left_right_motion_exact_timestamp_pairs':len(set(sides['left']) & set(sides['right'])),
            'physical_left_and_right_microphones_verified':False}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', type=Path)
    result = analyze(parser.parse_args().folder)
    print(json.dumps(result, indent=2, allow_nan=False))
    if not any(not t['recording_error'] and any(t.get('nonzero_samples_per_channel',[]))
               and any(t.get('joint_seconds_with_nonzero_audio_blocks_by_motion_side',{}).values()) for t in result['audio_tracks']):
        sys.exit(2)

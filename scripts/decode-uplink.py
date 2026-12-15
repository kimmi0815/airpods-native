"""Decode a continuous paired-device 0x58 recording into mono float PCM at transport cadence."""
import argparse
import base64
import hashlib
import json
import os
import struct
from pathlib import Path

import av
import numpy as np
from scipy.io import wavfile
from scipy.stats import theilslopes
from scipy.signal import welch

ASC = bytes.fromhex("f8e63000")
CLOCK_HZ = 24000  # NTPods/LibrePods uplink timestamp clock, checked against host timing below.


def parse_sdu(row):
    wire = base64.b64decode(row["frame"],validate=True)
    if (len(wire) < 28 or wire[:8] != bytes.fromhex("0400040058000100")
            or len(wire) != 10 + int.from_bytes(wire[8:10],"little")):
        raise ValueError("Invalid 0x58 SDU")
    pos = 22
    out = []
    while pos < len(wire):
        stamp, size = struct.unpack_from("<IB",wire,pos)
        pos += 5
        if not size or pos+size > len(wire):
            raise ValueError("Truncated audio access unit")
        out.append((stamp,wire[pos:pos+size]))
        pos += size
    saved = [(item["stamp"],base64.b64decode(item["payload"],validate=True)) for item in row["units"]]
    if out != saved:
        raise ValueError("Access units do not match the original SDU")
    return out


def decode(source):
    rows = [json.loads(s) for s in source.read_text().splitlines()]
    if len(rows) < 2:
        raise ValueError("At least two host-timed frames are needed to verify cadence")
    codec = av.CodecContext.create("aac","r")
    codec.extradata = ASC
    codec.sample_rate = 48000
    codec.layout = "mono"
    frames,stamps,first_stamps,starts = [],[],[],[]
    for r in rows:
        parsed = parse_sdu(r)
        first_stamps.append(parsed[0][0])
        starts.append(r["receivedUptime"])
        for stamp, payload in parsed:
            stamps.append(stamp)
            frames.extend(codec.decode(av.Packet(payload)))
    frames.extend(codec.decode(None))
    changes = np.diff(stamps) % (2**32)
    if not len(changes) or min(changes) <= 0 or len(set(changes)) != 1:
        raise ValueError("Missing or irregular audio units; split the input at discontinuities")
    decoder_rates = {f.sample_rate for f in frames}
    sample_counts = {f.samples for f in frames}
    if (len(frames) != len(stamps) or len(sample_counts) != 1 or len(decoder_rates) != 1
            or not all(len(f.layout.channels) == 1 and f.format.name == "fltp" for f in frames)):
        raise ValueError("Unexpected decoder format, buffering or packet loss")
    ticks = int(changes[0])
    samples_per_unit = sample_counts.pop()
    clock_rate = samples_per_unit*CLOCK_HZ/ticks
    host_span = starts[-1]-starts[0]
    device_span = float(sum(np.diff(first_stamps) % (2**32)))/CLOCK_HZ
    # Setup can deliver a backlog in the first callback. Compare long-term clock
    # rates using a robust slope, while preserving the uncorrected endpoint spans.
    transport=np.r_[0,np.cumsum(np.diff(first_stamps) % (2**32))]/CLOCK_HZ
    host_times=np.asarray(starts)-starts[0]
    anchors=np.unique(np.linspace(0,len(rows)-1,min(256,len(rows)),dtype=int))
    slope=float(theilslopes(host_times[anchors],transport[anchors]).slope)
    if not np.isfinite(slope) or host_span <= 0 or abs(slope-1) > .05:
        raise ValueError("Host timing is insufficient to validate the assumed transport clock")
    pcm = np.concatenate([frame.to_ndarray().reshape(-1) for frame in frames])
    if not np.isfinite(pcm).all():
        raise ValueError("Non-finite decoder samples")
    rate = int(round(clock_rate))
    freq,psd=welch(pcm.astype(float),fs=rate,nperseg=min(2048,len(pcm)),detrend="constant")
    # Digital power distribution of this take; no calibrated acoustic excitation.
    total=float(psd.sum())
    band_fraction={}
    for lo,hi in ((0,1000),(1000,4000),(4000,8000),(8000,12000),(12000,16000),(16000,24000),(24000,32000)):
        mask=(freq>=lo)&((freq<=hi) if hi==rate/2 else (freq<hi))
        band_fraction[f"{lo}-{hi}"]=float(psd[mask].sum()/total) if total else None
    rolloff=float(freq[np.searchsorted(np.cumsum(psd),.99*total)]) if total else None
    return pcm,rate,{"frames":len(rows),"access_units":len(stamps),"asc_hex":ASC.hex(),
                     "first_stamp":stamps[0],"last_stamp":stamps[-1],"stamp_step":ticks,
                     "clock_assumption_hz":CLOCK_HZ,"samples_per_access_unit":samples_per_unit,
                     "decoder_signaled_rate_hz":decoder_rates.pop(),"wav_timeline_rate_hz":rate,
                     "first_to_last_frame_host_seconds":host_span,
                     "first_to_last_frame_transport_seconds":device_span,
                     "host_seconds_per_transport_second_robust":slope,
                     "decoded_samples":len(pcm),"pcm_seconds":len(pcm)/rate,"observed_psd_p99_hz":rolloff,
                     "observed_band_power_fraction":band_fraction,
                     "exact_zero_fraction":float(np.mean(pcm==0)), "pcm_peak":float(np.max(np.abs(pcm))),
                     "pcm_rms":float(np.sqrt(np.mean(pcm.astype(float)**2))),
                     "source_sha256":hashlib.sha256(source.read_bytes()).hexdigest(),
                     "codec_library":list(av.library_versions["libavcodec"])}


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source",type=Path)
    parser.add_argument("wav",type=Path)
    parser.add_argument("summary",type=Path)
    args=parser.parse_args()
    os.umask(0o077)
    pcm,rate,summary=decode(args.source)
    wavfile.write(args.wav,rate,pcm)
    args.summary.write_text(json.dumps(summary,indent=2)+"\n")

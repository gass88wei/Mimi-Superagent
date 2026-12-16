"""Prepare matched probes. No real desktop input or model calls."""
import argparse
import csv
import hashlib
import random
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

from shapes import BLUE, targets


def sequence():
    atlas = {i: a for i, (_, _, a) in enumerate(targets(), 1)}
    rng = random.Random(74216)
    def circle(x, y):
        v, u = np.ogrid[:640, :640]
        return (u-x)**2 + (v-y)**2 < 40**2
    # The same unchanging reference precedes all ten repeat trials.
    for i in range(10):
        yield "reference", i, circle(210, 182)
        yield "repeat31", i, atlas[31]
    for axis, label in [(1, "x"), (0, "y")]:
        for i in range(25):
            for key in [27,31]:
                moved = np.roll(atlas[key],i,axis=axis)
                assert np.count_nonzero(moved)==np.count_nonzero(atlas[key]) and not moved[:8].any() and not moved[:,:8].any()
                yield label+str(key), i, moved
    yield "separator",0,circle(318,252)
    # Independent variable is hole displacement or length of a narrow extension.
    for offset in range(-30,31,5):
        button=Image.new("L",(640,640))
        d=ImageDraw.Draw(button)
        d.rounded_rectangle((380,352,539,471),radius=16,fill=1)
        x=460+offset
        d.ellipse((x-32,380,x+31,443),0)
        yield "hole",offset,np.asarray(button)>0
        n=(offset+30)*2
        tail=Image.new("L",(640,640))
        d=ImageDraw.Draw(tail)
        d.rectangle((104,112,199,207),1)
        if n:
            d.rectangle((200,154,199+n,165),1)
        yield "tail",n,np.asarray(tail)>0
    # A second approach direction can change the selected lobe without changing the target.
    anchors=[(116,330),(502,115),(112,514),(458,300)]*2
    rng.shuffle(anchors)
    for j,(x,y) in enumerate(anchors):
        yield "anchor",j,circle(x,y)
        yield "approach31",j,atlas[31]


def render(folder):
    folder.mkdir(exist_ok=False,parents=True)
    with (folder/"cases.csv").open("w") as f:
        w=csv.writer(f,lineterminator="\n")
        w.writerow(["case","group","level","mask_sha256"])
        last=None
        for i,(name,value,mask) in enumerate(sequence(),1):
            assert last is None or not (last & mask).any()
            rgb=np.empty((640,640,3),np.uint8)
            rgb[:]=(26,31,43)
            rgb[mask]=BLUE
            im=Image.fromarray(rgb)
            im.save(folder/f"{i}.png")
            (folder/f"{i}.bgra").write_bytes(im.convert("RGBA").tobytes("raw","BGRA"))
            w.writerow([i,name,value,hashlib.sha256(mask.tobytes()).hexdigest()])
            last=mask
    print(i)


if __name__=="__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument("folder",type=Path)
    render(parser.parse_args().folder)

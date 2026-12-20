# Viewing and movies

## `mapatlas view`

Write a web page that shows the maps of an atlas one at a time. The page is a single self-contained file: it needs a
current web browser and nothing else, so it can be made on a cluster, copied home and opened, or sent to someone.

```sh
mapatlas view run.jsonl.gz --geo precincts.zip --open
```

The columns of the geometry that name the precincts are read from the atlas. If it does not record them (see
[Key columns](add.md#Key-columns)), or the geometry has other names for them, give them with `--key`:

```sh
mapatlas view run.jsonl.gz --geo precincts.zip --key county,prec_id --open
mapatlas view grid.jsonl.gz --geo Data/grid_graph_10_by_10.json --key node_name -o grid.html
```

Two examples to run from the top folder of a clone of the repository, which has the atlases in `examples/` and the
Connecticut shapefile in `Data/`. The North Carolina atlas records its key columns. Its shapefile (21 MB) is not in the
repository, so the `curl` command downloads it into `Data/` first:

```sh
curl -L -o Data/northCarolinaPrecinct2021.zip \
  https://sites.math.duke.edu/~jonm/Redistricting/Atlas/NC/ShapeFile/northCarolinaPrecinct2021.zip
mapatlas view examples/atlas_ordered.jsonl.gz --geo Data/northCarolinaPrecinct2021.zip -o nc.html --open
```

The Connecticut atlas does not record them, so it needs `--key`:

```sh
mapatlas view examples/cycleWalk_ct_slice.jsonl.gz --geo Data/shapefile_CT.zip --key NAME -o ct.html --open
```

`--geo` is a shapefile (`.shp`, or a `.zip` holding one) or a node-link graph JSON whose nodes have `x_location` and
`y_location`. `--key` names the column(s) that match the atlas's node names, coarsest first. Leave it out if the
atlas records them (`levels in graph` in `mapatlas info`) and the geometry's columns have the same names, as for the
North Carolina example above; a column that is missing is an error that lists the ones there are. With
`county,prec_id` a node may be named by both parts, by the county alone (multiscale atlases), or by the two joined
into one string, `DAVIDSON_18` (`--key-join` changes the `_`). Formats v1 and v2 are both read.

In the page: arrow keys step, Home and End jump to the first and last map, typing a number and Enter goes to that
map, `p` plays, `b` and `c` toggle precinct borders and county lines, `i` shows the map's data, the mouse wheel zooms
and dragging pans. `?` lists every key.

District numbers are matched to the previous map shown, so a district keeps its color from map to map
(`--align first` or `--align none` change that; `--weight-population` with `--population-attr` matches by population
instead of by number of precincts). `--every`, `--range` and `--max-maps` choose the maps: at most 20,000 are shown
unless told otherwise (an NC congressional run of 10,000 maps makes a page of about 9 MB).

Without `-o` the page is written beside the atlas as `<atlas>.view.html`.

### Serving a large atlas: `--serve`

```sh
mapatlas view run.jsonl.gz --geo precincts.zip --serve --open
```

Nothing is written. The command serves the same page from your computer, shows maps as soon as the first are read,
and runs until Ctrl-C. Every selected map can be looked at (`--max-maps` does not apply). The maps are kept in
memory: about 3 kB each for a state of 2,650 precincts, so 100,000 maps take about 300 MB on top of the roughly
1 GB the command uses for such a state.

The server listens on 127.0.0.1 only, and the address printed carries a random token without which it answers
nothing. To look at an atlas on another machine, run the command there with a fixed port and forward it:

```sh
mapatlas view run.jsonl.gz --geo precincts.zip --serve --port 8765   # on the other machine
ssh -L 8765:127.0.0.1:8765 thathost                                  # on yours
```

then open the address the command printed. The installed `mapatlas view` uses 4 threads unless
`JULIA_NUM_THREADS` says otherwise.

## `mapatlas movie`

Make a movie of the maps of an atlas, one map per frame, as `.mp4` or `.gif`.

```sh
mapatlas movie run.jsonl.gz --geo precincts.zip --range 1:500 -o run.mp4
mapatlas movie run.jsonl.gz --geo precincts.zip --every 20 --show get_log_spanning_forests
```

As for `mapatlas view`, `--key` is needed only if the atlas does not record its key columns or the geometry has other
names for them. For the example atlases, from a clone of the repository (with the North Carolina shapefile downloaded
as [above](#mapatlas-view)):

```sh
mapatlas movie examples/atlas_ordered.jsonl.gz --geo Data/northCarolinaPrecinct2021.zip -o nc.mp4 --show get_log_spanning_forests
mapatlas movie examples/cycleWalk_ct_slice.jsonl.gz --geo Data/shapefile_CT.zip --key NAME -o ct.mp4 --show get_log_spanning_forests
```

The [ffmpeg](https://ffmpeg.org) it runs comes with the package (FFMPEG_jll), so nothing needs installing.
`--geo`, `--key`, `--range`, `--every`, `--align` and the other geometry and matching options
are those of `mapatlas view`, and the colors are the same. `--fps` sets the maps a second (default 8), `--width`
the size (default 1600 pixels, 800 for a GIF). Above each map is its number, with the value of a data field if
`--show` names one; `--no-caption` leaves it off. At most 3,000 maps are shown unless `--max-frames` says otherwise.
Without `-o` the movie is written beside the atlas as `<atlas>.mp4`.


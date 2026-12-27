# Editable ink centerlines

The independent data files in [the asset bundle](../app/assets/handwriting/) retain the following terms. The application samples only the paths for requested characters.

* [MakeMeAHanzi graphics](https://github.com/skishore/makemeahanzi/tree/bddc96d41bef78427ed0e034e9f7e31d71fd1b92) derives from Arphic PL KaitiM GB and PL UKai. Copyright © 1999 Arphic Technology Co., Ltd. On 2026-12-27 Coursive extracted medians, inverted Y, quantized coordinates and added a Unicode index. The entire modified data file, han.bin, is freely available under the [Arphic Public License](centerlines/APL/english/ARPHICPL.TXT). See [upstream notices](centerlines/COPYING). No dictionary data is included.
* [Hershey font data](https://github.com/kamalmostafa/hershey-fonts/tree/1356bf2f83d380fcef68c887e88675eb9d445d86/hershey-fonts) was created by Dr. A. V. Hershey at the U.S. National Bureau of Standards. James Hurt created the distribution format. Coursive converted rowmans and greeks into indexed polylines in simplex.bin and added geometric operators. See the [full acknowledgements and use restrictions](centerlines/hershey-fonts.notes). No library code is included.

To regenerate both assets, run [pack.py](centerlines/pack.py) with the two pinned repository roots in the order above and the output directory. Distribute the bundled license and acknowledgements alongside the data files.

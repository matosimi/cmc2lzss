using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using Sf.Asap;

namespace SapRExport
{
    /// <summary>
    /// Runs an assembled player (.xex, see players/lz16) in the 6502 core from the ASAP copy and
    /// checks every update against the normalised SAP-R rows it was built from. Optionally writes
    /// the sound the player makes (WAV, stereo 16-bit 44.1 kHz) from the POKEY writes with their
    /// cycle timing, and <see cref="RenderSap"/> writes the reference sound of the .sap rows.
    ///
    /// The player's songs table (5 bytes per part: start word, end word, next part * 5) is read
    /// from the player's memory, and the frames run the way the player's main loop does: the end of
    /// a part sets song_finished = 0 and the next frame's first update runs init_song (inside
    /// decode_update). Part k of the table is checked against the k-th .sap file. Variables are
    /// found in the player's listing (.lst next to the .xex).
    /// </summary>
    public static class PlayerTest
    {
        private const int InitEntry = 0x0600;   // jmp init_song
        private const int PlayEntry = 0x0603;   // jmp play_frame
        private const int CycleLimit = WavRender.PalFrameCycles;   // one PAL frame per player call
        private const int FrameCycles = WavRender.PalFrameCycles;  // PAL 50 Hz frame (the emulator's video timing for an .xex)
        private const int FirstUpdateCycle = 30 * 228;  // the players sync to VCOUNT 30 (VCOUNT = cycle / 228)
        private const int UpdateGapCycles = 15 * 228;   // vcpause: 15 VCOUNT steps (30 scanlines) between the two updates
        private const int EntrySize = 5;        // bytes per songs table entry
        private const int Passes = 4;           // parts played in the chain (an intro + loop song: intro, loop, loop, loop)
        private const int MaxFrames = 200000;

        // Header of a SAP-R file: SAP, AUTHOR, NAME, TYPE R, then a blank line. Its length varies.
        private static int HeaderLength(byte[] raw)
        {
            for (int i = 0; i + 3 < raw.Length; i++)
                if (raw[i] == '\r' && raw[i + 1] == '\n' && raw[i + 2] == '\r' && raw[i + 3] == '\n')
                    return i + 4;
            throw new InvalidDataException("no blank line after the SAP header");
        }

        // Expected updates for a SAP-R file: update k is row k (row 0 is the first update of the part).
        // Returns the update list; rows = number of rows (updates) in the file.
        private static List<byte[]> ExpectedUpdates(string sapr, int valuesPerRow, out int rows)
        {
            byte[] raw = File.ReadAllBytes(sapr);
            int headerLen = HeaderLength(raw);
            rows = (raw.Length - headerLen) / valuesPerRow;
            var expected = new List<byte[]>();
            for (int k = 0; k < rows; k++)
            {
                var u = new byte[18];
                for (int i = 0; i < 18; i++)
                    u[i] = Program.NormValue(i % 9, raw[headerLen + k * valuesPerRow + i]);
                expected.Add(u);
            }
            return expected;
        }

        /// <summary>Addresses of labels in a MADS listing (.lst). Lines look like "  51 = 00C1  name .ds 1" or "3D75  name".</summary>
        private static Dictionary<string, int> ReadListing(string lst)
        {
            if (!File.Exists(lst))
                throw new FileNotFoundException("listing not found: " + lst + " (assemble the player with -l:<name>.lst)");
            var re = new Regex(@"^\s*\d+\s+(?:=\s*)?([0-9A-Fa-f]{4})\s+([A-Za-z_]\w*)");
            // self-modifying variable: "lda name:#$ff" makes name the address of the immediate byte
            var reImm = new Regex(@"^\s*\d+\s+([0-9A-Fa-f]{4})\s+(?:[0-9A-Fa-f]{2}\s+)+.*?\b([A-Za-z_]\w*):#");
            var labels = new Dictionary<string, int>();
            foreach (string line in File.ReadAllLines(lst))
            {
                Match m = re.Match(line);
                if (m.Success && !labels.ContainsKey(m.Groups[2].Value))
                {
                    labels[m.Groups[2].Value] = Convert.ToInt32(m.Groups[1].Value, 16);
                    continue;
                }
                m = reImm.Match(line);
                if (m.Success && !labels.ContainsKey(m.Groups[2].Value))
                    labels[m.Groups[2].Value] = Convert.ToInt32(m.Groups[1].Value, 16) + 1;
            }
            return labels;
        }

        private static int Need(Dictionary<string, int> labels, string name)
        {
            int addr;
            if (!labels.TryGetValue(name, out addr))
                throw new InvalidDataException("label " + name + " not found in the listing");
            return addr;
        }

        /// <param name="xex">Player binary (MADS output). Its listing must be next to it (.lst).</param>
        /// <param name="valuesPerRow">Values per SAP-R row: 18 for stereo.</param>
        /// <param name="getByte">Address of get_byte in the player listing. The stream pointer is the
        /// operand at getByte+1; after each part it must equal that part's end address.</param>
        /// <param name="songs">Address of the songs table in the player listing.</param>
        /// <param name="updatesPerFrame">UPD the player was built with (1 or 2).</param>
        /// <param name="saps">Raw SAP-R files, one per songs table entry, in table order (entry 0 first).</param>
        /// <param name="wavPath">If not null, the sound the player makes is written here.</param>
        public static int Run(string xex, int valuesPerRow, int getByte, int songs, int updatesPerFrame,
                              IList<string> saps, string wavPath)
        {
            if (valuesPerRow != 18)
                throw new ArgumentException("the test harness covers the 18-value (stereo) players only");
            if (saps.Count == 0)
                throw new ArgumentException("at least one .sap file is needed");

            var asap = new ASAP();
            asap.LoadXex(xex);
            var mem = asap.Cpu.Memory;
            Dictionary<string, int> labels = ReadListing(Path.ChangeExtension(xex, ".lst"));
            int sfAddr = Need(labels, "song_finished");
            int nextAddr = Need(labels, "next_idx");
            int endLoAddr = Need(labels, "song_end_lo");
            int endHiAddr = Need(labels, "song_end_hi");

            // Read the songs table: start, end, next part (as an entry offset / 5).
            var parts = new List<Part>();
            for (int k = 0; k < saps.Count; k++)
            {
                int off = songs + k * EntrySize;
                int rows;
                var part = new Part
                {
                    Index = k,
                    Start = mem[off] | (mem[off + 1] << 8),
                    End = mem[off + 2] | (mem[off + 3] << 8),
                    Next = mem[off + 4] / EntrySize,
                };
                part.Expected = ExpectedUpdates(saps[k], valuesPerRow, out rows);
                part.Rows = rows;
                parts.Add(part);
            }
            foreach (Part p in parts)
                if (p.Next < 0 || p.Next >= parts.Count)
                    throw new InvalidDataException("songs entry " + p.Index + " points to entry " + p.Next +
                                                   ", but only " + parts.Count + " .sap files were given");

            var writes = new List<int>();   // POKEY index 0..17 per write, since the start of the current part
            var values = new List<byte>();
            int stimer = 0;                 // STIMER writes ($D209 / $D219): phase resets
            asap.PokeyWriteHook = (addr, data) =>
            {
                int reg = addr & 0x0F;
                if (reg == 9)
                {
                    stimer++;
                    return;
                }
                if (reg > 8)
                    return;
                writes.Add((addr & 0x10) != 0 ? 9 + reg : reg);
                values.Add((byte)data);
            };

            var pcm = wavPath != null ? new List<byte>() : null;
            if (pcm != null)
                asap.Pokeys.Initialize(false, true);  // PAL, stereo: same as RunRoutine does on its first call

            // Start: the first update of the first frame runs init_song for songs+0 (as the player's start does).
            mem[sfAddr] = 0;
            mem[nextAddr] = 0;

            var lines = new List<string>();
            string first = null;
            int mismatches = 0;
            bool allOk = true;
            int cur = 0;
            int pass = 0;
            int frames = 0;
            while (pass < Passes && frames < MaxFrames)
            {
                if (pcm != null)
                    asap.Pokeys.StartFrame();
                asap.RunRoutine(PlayEntry, CycleLimit);
                if (pcm != null)
                    AppendFrameAudio(asap, pcm);
                frames++;

                int ptr = mem[getByte + 1] | (mem[getByte + 2] << 8);
                int end = mem[endLoAddr] | (mem[endHiAddr] << 8);
                if (ptr != end)
                    continue;

                // The part has ended. Compare its updates with its .sap.
                Part p = parts[cur];
                int updates = writes.Count / 18;
                int passMismatch = 0;
                for (int k = 0; k < updates; k++)
                {
                    var state = new byte[18];
                    var seen = new bool[18];
                    for (int j = 0; j < 18; j++)
                    {
                        int idx = writes[k * 18 + j];
                        state[idx] = values[k * 18 + j];
                        seen[idx] = true;
                    }
                    for (int i = 0; i < 18; i++)
                    {
                        if (!seen[i])
                        {
                            passMismatch++;
                            if (first == null)
                                first = "pass " + (pass + 1) + ", update " + k + ": register " + i + " not written";
                            continue;
                        }
                        if (k < p.Expected.Count && state[i] != p.Expected[k][i])
                        {
                            passMismatch++;
                            if (first == null)
                                first = "pass " + (pass + 1) + ", update " + k + ", register " + i + ": player $" +
                                        state[i].ToString("X2") + ", expected $" + p.Expected[k][i].ToString("X2");
                        }
                    }
                }
                bool endOk = ptr == p.End;
                bool countOk = updates == p.Rows;
                mismatches += passMismatch;
                allOk &= endOk && countOk && passMismatch == 0;

                lines.Add("pass " + (pass + 1) + "  : part " + p.Index + " $" + p.Start.ToString("X4") + "-$" +
                          p.End.ToString("X4") + ", next " + p.Next + ", rows " + p.Rows + ", updates " + updates +
                          " of " + p.Rows + (countOk ? "" : " (COUNT MISMATCH)") +
                          ", mismatch " + passMismatch + ", pointer $" + ptr.ToString("X4") +
                          (endOk ? " (consumed exactly)" : " (NOT at part end $" + p.End.ToString("X4") + ")"));

                writes.Clear();
                values.Clear();
                cur = p.Next;
                pass++;
                mem[sfAddr] = 0;    // the player's main loop does this at the end of a part
            }

            foreach (string l in lines)
                Console.WriteLine(l);
            Console.WriteLine("frames   : " + frames);
            Console.WriteLine("STIMER   : " + stimer + " writes (phase resets; 2 per flagged row, 0 without PHASE)");
            Console.WriteLine("mismatch : " + mismatches + (first != null ? "  first: " + first : ""));
            bool pass2 = mismatches == 0 && allOk && pass == Passes;
            Console.WriteLine(pass2 ? "result   : PASS" : "result   : FAIL");
            if (pcm != null)
            {
                WriteWav(wavPath, pcm);
                Console.WriteLine("wav      : " + wavPath + "  (" + (pcm.Count / 4) + " samples, the player's own sound)");
            }
            return pass2 ? 0 : 3;
        }

        /// <summary>
        /// Reference sound: the rows of the .sap files, played in the given order (sequence = indices into
        /// saps), through the same POKEY model. Update k of a frame is at the same cycle as the player's update.
        /// Phase reset (STIMER) writes are not in the .sap, so use files without mono-safe=phase.
        /// </summary>
        public static void RenderSap(string wavPath, int updatesPerFrame, int[] sequence, IList<string> saps)
        {
            if (updatesPerFrame < 1 || updatesPerFrame > 2)
                throw new ArgumentException("updates-per-frame must be 1 or 2");
            var asap = new ASAP();
            asap.Pokeys.Initialize(false, true);  // PAL, stereo
            var pcm = new List<byte>();
            foreach (int s in sequence)
            {
                byte[] raw = File.ReadAllBytes(saps[s]);
                int headerLen = HeaderLength(raw);
                int rows = (raw.Length - headerLen) / 18;
                for (int f = 0; f < rows / updatesPerFrame; f++)
                {
                    asap.Pokeys.StartFrame();
                    for (int u = 0; u < updatesPerFrame; u++)
                    {
                        int k = f * updatesPerFrame + u;
                        int cycle = FirstUpdateCycle + u * (updatesPerFrame > 1 ? UpdateGapCycles : 0);
                        for (int reg = 0; reg < 9; reg++)
                        {
                            asap.Pokeys.Poke(reg, raw[headerLen + k * 18 + reg], cycle);
                            asap.Pokeys.Poke(0x10 | reg, raw[headerLen + k * 18 + 9 + reg], cycle);
                        }
                    }
                    AppendFrameAudio(asap, pcm);
                }
            }
            WriteWav(wavPath, pcm);
            Console.WriteLine("wav      : " + wavPath + "  (" + (pcm.Count / 4) + " samples, reference from the .sap rows)");
        }

        // Ends the current frame (PAL length, as the harness runs the player) and appends its samples.
        private static void AppendFrameAudio(ASAP asap, List<byte> pcm)
        {
            WavRender.AppendFrameAudio(asap.Pokeys, FrameCycles, pcm);
        }

        /// <summary>
        /// Compares two 16-bit stereo WAV files written by this tool: length, peak and RMS of the signal,
        /// and RMS of the difference (sample by sample, both from the start).
        /// </summary>
        public static void CompareWav(string a, string b, double blockMs)
        {
            byte[] da = ReadPcm(a), db = ReadPcm(b);
            int n = Math.Min(da.Length, db.Length) / 2;
            double sigA = 0, sigB = 0, diff = 0;
            int peakA = 0, peakB = 0;
            for (int i = 0; i < n; i++)
            {
                int x = (short)(da[2 * i] | (da[2 * i + 1] << 8));
                int y = (short)(db[2 * i] | (db[2 * i + 1] << 8));
                sigA += (double)x * x;
                sigB += (double)y * y;
                double d = x - y;
                diff += d * d;
                peakA = Math.Max(peakA, Math.Abs(x));
                peakB = Math.Max(peakB, Math.Abs(y));
            }
            Console.WriteLine("samples  : " + (da.Length / 4) + " / " + (db.Length / 4) + " (stereo frames, " + a + " / " + b + ")");
            Console.WriteLine("peak     : " + peakA + " / " + peakB);
            Console.WriteLine("rms      : " + Math.Sqrt(sigA / Math.Max(n, 1)).ToString("0.0", CultureInfo.InvariantCulture) + " / " + Math.Sqrt(sigB / Math.Max(n, 1)).ToString("0.0", CultureInfo.InvariantCulture));
            double rmsDiff = Math.Sqrt(diff / Math.Max(n, 1));
            double rmsSig = Math.Sqrt((sigA + sigB) / 2 / Math.Max(n, 1));
            Console.WriteLine("rms diff : " + rmsDiff.ToString("0.0", CultureInfo.InvariantCulture) + "  (" + (rmsSig > 0 ? (100 * rmsDiff / rmsSig).ToString("0.0", CultureInfo.InvariantCulture) : "-") + "% of the signal level)");

            // Level envelope: RMS of each 1 ms block (mono), in log units. Phase of the square waves does not
            // matter here, so this shows whether the loudness and its timing match.
            int block = Math.Max(1, (int)Math.Round(blockMs * 44.1));
            double[] ea = Envelope(da, block), eb = Envelope(db, block);
            int m = Math.Min(ea.Length, eb.Length);
            int bestLag = 0;
            double best = -2;
            int maxLag = Math.Max(1, (int)Math.Round(60.0 / blockMs));   // search +-60 ms
            for (int lag = -maxLag; lag <= maxLag; lag++)
            {
                double c = Correlation(ea, eb, lag, m);
                if (c > best)
                {
                    best = c;
                    bestLag = lag;
                }
            }
            Console.WriteLine("envelope : block " + blockMs.ToString("0.0", CultureInfo.InvariantCulture) + " ms, correlation at lag 0 = " + Correlation(ea, eb, 0, m).ToString("0.000", CultureInfo.InvariantCulture));
            Console.WriteLine("envelope : best correlation " + best.ToString("0.000", CultureInfo.InvariantCulture) + " at lag " + (bestLag * blockMs).ToString("0.0", CultureInfo.InvariantCulture) + " ms (positive = second file is late)");
            double dbSum = 0;
            int dbCount = 0;
            for (int i = 0; i < m; i++)
            {
                int j = i + bestLag;
                if (j < 0 || j >= m)
                    continue;
                dbSum += Math.Abs(Math.Log10(ea[i] + 1) - Math.Log10(eb[j] + 1));
                dbCount++;
            }
            if (dbCount > 0)
                Console.WriteLine("envelope : mean level difference at that lag " + (20 * dbSum / dbCount).ToString("0.0", CultureInfo.InvariantCulture) + " dB");
        }

        // RMS per block of `block` stereo frames (mono mix).
        private static double[] Envelope(byte[] pcm, int block)
        {
            int frames = pcm.Length / 4;
            int blocks = frames / block;
            var env = new double[blocks];
            for (int b = 0; b < blocks; b++)
            {
                double s = 0;
                for (int i = b * block; i < (b + 1) * block; i++)
                {
                    int l = (short)(pcm[4 * i] | (pcm[4 * i + 1] << 8));
                    int r = (short)(pcm[4 * i + 2] | (pcm[4 * i + 3] << 8));
                    double x = (l + r) / 2.0;
                    s += x * x;
                }
                env[b] = Math.Sqrt(s / block);
            }
            return env;
        }

        // Correlation of the log envelopes, a[i] with b[i + lag].
        private static double Correlation(double[] a, double[] b, int lag, int m)
        {
            double sa = 0, sb = 0, saa = 0, sbb = 0, sab = 0;
            int count = 0;
            for (int i = 0; i < m; i++)
            {
                int j = i + lag;
                if (j < 0 || j >= m)
                    continue;
                double x = Math.Log10(a[i] + 1), y = Math.Log10(b[j] + 1);
                sa += x;
                sb += y;
                saa += x * x;
                sbb += y * y;
                sab += x * y;
                count++;
            }
            if (count < 2)
                return 0;
            double cov = sab / count - (sa / count) * (sb / count);
            double va = saa / count - (sa / count) * (sa / count);
            double vb = sbb / count - (sb / count) * (sb / count);
            return va > 0 && vb > 0 ? cov / Math.Sqrt(va * vb) : 0;
        }

        private static byte[] ReadPcm(string path)
        {
            byte[] raw = File.ReadAllBytes(path);
            // find the "data" chunk
            for (int i = 12; i + 8 <= raw.Length; )
            {
                int size = raw[i + 4] | (raw[i + 5] << 8) | (raw[i + 6] << 16) | (raw[i + 7] << 24);
                if (raw[i] == 'd' && raw[i + 1] == 'a' && raw[i + 2] == 't' && raw[i + 3] == 'a')
                {
                    int len = Math.Min(size, raw.Length - (i + 8));
                    var pcm = new byte[len];
                    Array.Copy(raw, i + 8, pcm, 0, len);
                    return pcm;
                }
                i += 8 + size;
            }
            throw new InvalidDataException("no data chunk in " + path);
        }

        private static void WriteWav(string path, List<byte> pcm)
        {
            WavRender.WriteWav(path, pcm);
        }

        private sealed class Part
        {
            public int Index;                 // entry index in the songs table (= .sap file index)
            public int Start, End;            // data start and end address
            public int Next;                  // index of the part that follows
            public int Rows;                  // data rows in the .sap
            public List<byte[]> Expected;     // expected updates (Rows)
        }
    }
}

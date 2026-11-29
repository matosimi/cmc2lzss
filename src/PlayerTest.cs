using System;
using System.Collections.Generic;
using System.IO;
using Sf.Asap;

namespace SapRExport
{
    /// <summary>
    /// Runs an assembled player (.xex, see players/lz16) in the 6502 core from the ASAP
    /// copy and checks every update against the normalised SAP-R rows it was built from.
    /// Each update writes 18 POKEY values (base 0..8, then stereo 9..17), so the write stream is
    /// split into groups of 18, one per update.
    ///
    /// The player's "songs" table (5 bytes per part: start word, end word, next part * 5) is read
    /// from the player's memory. Part k of the table is checked against the k-th .sap file. The
    /// harness plays the chain the way the player does: init_song with X = the part's offset, the
    /// frames of that part, then the next part, for <see cref="Passes"/> parts in total.
    /// </summary>
    public static class PlayerTest
    {
        private const int InitEntry = 0x0600;   // jmp init_song (X = songs offset of the part)
        private const int PlayEntry = 0x0603;   // jmp play_frame
        private const int CycleLimit = 29868;   // one NTSC frame per call is plenty for a player call
        private const int EntrySize = 5;        // bytes per songs table entry
        private const int Passes = 4;           // parts played in the chain (an intro + loop song: intro, loop, loop, loop)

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
                int src = k;
                var u = new byte[18];
                for (int i = 0; i < 18; i++)
                    u[i] = Program.NormValue(i % 9, raw[headerLen + src * valuesPerRow + i]);
                expected.Add(u);
            }
            return expected;
        }

        /// <param name="xex">Player binary (MADS output).</param>
        /// <param name="valuesPerRow">Values per SAP-R row: 18 for stereo.</param>
        /// <param name="getByte">Address of get_byte in the player listing. The stream pointer is the
        /// operand at getByte+1; after each part it must equal that part's end address.</param>
        /// <param name="songs">Address of the songs table in the player listing.</param>
        /// <param name="updatesPerFrame">UPD the player was built with (1 or 2).</param>
        /// <param name="saps">Raw SAP-R files, one per songs table entry, in table order (entry 0 first).</param>
        public static int Run(string xex, int valuesPerRow, int getByte, int songs, int updatesPerFrame, IList<string> saps)
        {
            if (valuesPerRow != 18)
                throw new ArgumentException("the test harness covers the 18-value (stereo) players only");
            if (saps.Count == 0)
                throw new ArgumentException("at least one .sap file is needed");

            var asap = new ASAP();
            asap.LoadXex(xex);
            var mem = asap.Cpu.Memory;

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

            var writes = new List<int>();   // POKEY index 0..17 per write, in order (current pass)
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

            var lines = new List<string>();
            string first = null;
            int mismatches = 0;
            bool allOk = true;
            int cur = 0;
            for (int pass = 0; pass < Passes; pass++)
            {
                Part p = parts[cur];
                writes.Clear();
                values.Clear();

                asap.Cpu.X = p.Index * EntrySize;          // songs offset for init_song
                asap.RunRoutine(InitEntry, CycleLimit);
                int frames = p.Rows / updatesPerFrame;         // whole frames: rows are the updates
                for (int f = 0; f < frames; f++)
                    asap.RunRoutine(PlayEntry, CycleLimit);

                // Split the writes into updates of 18 values and compare each with the expected update.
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

                int ptr = mem[getByte + 1] | (mem[getByte + 2] << 8);
                bool endOk = ptr == p.End;
                bool countOk = updates == p.Rows;
                mismatches += passMismatch;
                allOk &= endOk && countOk && passMismatch == 0;

                lines.Add("pass " + (pass + 1) + "  : part " + p.Index + " $" + p.Start.ToString("X4") + "-$" +
                          p.End.ToString("X4") + ", next " + p.Next + ", rows " + p.Rows + ", updates " + updates +
                          " of " + p.Rows + (countOk ? "" : " (COUNT MISMATCH)") +
                          ", mismatch " + passMismatch + ", pointer $" + ptr.ToString("X4") +
                          (endOk ? " (consumed exactly)" : " (NOT at part end $" + p.End.ToString("X4") + ")"));
                cur = p.Next;
            }

            foreach (string l in lines)
                Console.WriteLine(l);
            Console.WriteLine("STIMER   : " + stimer + " writes (phase resets; 2 per flagged row, 0 without PHASE)");
            Console.WriteLine("mismatch : " + mismatches + (first != null ? "  first: " + first : ""));
            bool pass2 = mismatches == 0 && allOk;
            Console.WriteLine(pass2 ? "result   : PASS" : "result   : FAIL");
            return pass2 ? 0 : 3;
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

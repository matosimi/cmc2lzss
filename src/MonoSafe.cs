using System;
using System.Collections.Generic;

namespace SapRExport
{
    /// <summary>
    /// Optional fix for "same pitch on left and right". When a left and a right voice have the same
    /// period, their waveforms are identical up to a fixed phase, and a mono downmix (L+R) cancels them
    /// wherever the phase is near 180 degrees.
    ///
    ///   detune: move the right-side voice's AUDF by +1 (or -1) while the clash lasts. The two waveforms
    ///           drift apart, so the cancellation becomes a slow beat. Costs a small pitch error, about
    ///           1/(AUDF+1) of the note. Voices with AUDF below MinDetuneAudf are left alone.
    ///   phase:  write STIMER on both chips (back to back) when the set of clashing pitches changes.
    ///           Both dividers restart in phase, so the waveforms add instead of cancelling. Pitch stays
    ///           exact. Costs one extra stream (a 0/1 flag per row). Side effect: STIMER also restarts the
    ///           other voices on that chip.
    ///
    /// The period model is simplified: channels joined by AUDCTL (16-bit) and the cross-clocked modes
    /// are not compared, and noise voices (distortion 100) are ignored.
    /// </summary>
    public static class MonoSafe
    {
        public const int FlagIndex = 18;     // phase mode: flag byte appended to each row
        public const int MinDetuneAudf = 8;  // detune only pitches with enough resolution

        public sealed class Result
        {
            public List<byte[]> Rows;        // 18 values per row, plus the flag byte in phase mode
            public int RowsBefore;           // rows with a left/right clash before the fix
            public int RowsAfter;            // rows with a clash after the fix (detune mode)
            public int VoicesDetuned;        // right-side voice-rows changed by +/-1 AUDF
            public int VoicesSkipped;        // clashing voice-rows left alone (AUDF too small)
            public int ResetRows;            // phase mode: rows that start with a STIMER reset
        }

        /// <param name="rows">Captured rows (18 values each).</param>
        /// <param name="mode">detune or phase. Anything else returns the rows unchanged.</param>
        public static Result Apply(List<byte[]> rows, string mode)
        {
            var res = new Result { Rows = new List<byte[]>(rows.Count) };
            bool detune = mode == "detune";
            bool phase = mode == "phase";
            var detuneDir = new int[4];          // per right-side channel: +1, -1 or 0 (not detuned)
            string prevSig = "";

            for (int k = 0; k < rows.Count; k++)
            {
                byte[] src = new byte[18];
                for (int i = 0; i < 18; i++)
                    src[i] = Program.NormValue(i % 9, rows[k][i]);

                List<Clash> clashes = FindClashes(src);
                if (clashes.Count > 0)
                    res.RowsBefore++;

                byte[] outRow = (byte[])src.Clone();
                if (detune)
                {
                    bool[] clashingRight = new bool[4];
                    foreach (Clash c in clashes)
                        clashingRight[c.Right] = true;

                    for (int b = 0; b < 4; b++)
                    {
                        if (!clashingRight[b])
                        {
                            detuneDir[b] = 0;
                            continue;
                        }
                        int audfIndex = 9 + 2 * b;
                        int audf = src[audfIndex];
                        if (detuneDir[b] == 0)
                        {
                            if (audf < MinDetuneAudf)
                            {
                                res.VoicesSkipped++;
                                continue;
                            }
                            detuneDir[b] = audf < 255 ? 1 : -1;
                        }
                        outRow[audfIndex] = (byte)(audf + detuneDir[b]);
                        res.VoicesDetuned++;
                    }

                    if (FindClashes(outRow).Count > 0)
                        res.RowsAfter++;
                }

                if (phase)
                {
                    string sig = Signature(clashes);
                    bool reset = sig.Length > 0 && sig != prevSig;
                    if (reset)
                        res.ResetRows++;
                    prevSig = sig;

                    var withFlag = new byte[FlagIndex + 1];
                    Array.Copy(outRow, withFlag, FlagIndex);
                    withFlag[FlagIndex] = (byte)(reset ? 1 : 0);
                    res.Rows.Add(withFlag);
                }
                else
                {
                    res.Rows.Add(outRow);
                    if (!detune && clashes.Count > 0)
                        res.RowsAfter++;
                }
            }

            if (phase)
                res.RowsAfter = res.RowsBefore;   // phase mode does not change the pitches
            return res;
        }

        private struct Voice
        {
            public int Channel;
            public int Period;
        }

        private struct Clash
        {
            public int Left;
            public int Right;
            public int Period;
        }

        private static List<Clash> FindClashes(byte[] row)
        {
            var result = new List<Clash>();
            List<Voice> left = Voices(row, 0);
            List<Voice> right = Voices(row, 9);
            foreach (Voice l in left)
                foreach (Voice r in right)
                    if (l.Period == r.Period)
                        result.Add(new Clash { Left = l.Channel, Right = r.Channel, Period = l.Period });
            return result;
        }

        // Audible, pitched voices of one POKEY (base = 0 or 9). Period in units of the 1.79 MHz clock.
        private static List<Voice> Voices(byte[] row, int baseIndex)
        {
            var list = new List<Voice>();
            int audctl = row[baseIndex + 8];
            for (int ch = 0; ch < 4; ch++)
            {
                if (!Comparable(ch, audctl))
                    continue;
                int audf = row[baseIndex + 2 * ch];
                int audc = row[baseIndex + 2 * ch + 1];
                if ((audc & 0x0F) == 0 || (audc & 0xE0) == 0x80)
                    continue;                      // silent, or noise only
                list.Add(new Voice { Channel = ch, Period = Divisor(ch, audctl) * (audf + 1) });
            }
            return list;
        }

        private static bool Comparable(int ch, int audctl)
        {
            if ((audctl & 0x10) != 0 && ch < 2) return false;   // 16-bit join 1+2
            if ((audctl & 0x08) != 0 && ch >= 2) return false;  // 16-bit join 3+4
            if ((audctl & 0x04) != 0 && ch == 0) return false;  // channel 1 clocked from channel 3
            if ((audctl & 0x02) != 0 && ch == 1) return false;  // channel 2 clocked from channel 4
            return true;
        }

        private static int Divisor(int ch, int audctl)
        {
            switch (ch)
            {
                case 0: return (audctl & 0x40) != 0 ? 1 : (audctl & 0x01) != 0 ? 114 : 28;
                case 1: return (audctl & 0x01) != 0 ? 114 : 28;
                case 2: return (audctl & 0x20) != 0 ? 1 : 28;
                default: return 28;
            }
        }

        // Sorted distinct clashing periods. Empty when there is no clash.
        private static string Signature(List<Clash> clashes)
        {
            if (clashes.Count == 0)
                return "";
            var periods = new List<int>();
            foreach (Clash c in clashes)
                if (!periods.Contains(c.Period))
                    periods.Add(c.Period);
            periods.Sort();
            return string.Join(",", periods);
        }
    }
}

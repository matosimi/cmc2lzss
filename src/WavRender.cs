using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using Sf.Asap;

namespace SapRExport
{
    /// <summary>
    /// WAV output through the POKEY sound model of the ASAP copy: 44100 Hz, 16-bit, stereo
    /// (left = base POKEY, right = stereo POKEY).
    /// </summary>
    internal static class WavRender
    {
        internal const int NtscFrameCycles = 29868;
        internal const int PalFrameCycles = 35568;

        /// <summary>
        /// Ends the current frame in the POKEY model and appends its samples (stereo, S16LE).
        /// Same steps as ASAP's DoFrame after the CPU has run the frame.
        /// </summary>
        internal static void AppendFrameAudio(PokeyPair pk, int frameCycles, List<byte> pcm)
        {
            for (int i = 3;; i >>= 1)
            {
                pk.BasePokey.Channels[i].EndFrame(frameCycles);
                pk.ExtraPokey.Channels[i].EndFrame(frameCycles);
                if (i == 0)
                    break;
            }
            pk.EndFrame(frameCycles);
            int n = pk.ReadySamplesEnd;
            var buf = new byte[n * 4];
            pk.Generate(buf, 0, n, ASAPSampleFormat.S16LE);
            pcm.AddRange(buf);
        }

        /// <summary>16-bit stereo PCM WAV, 44100 Hz.</summary>
        internal static void WriteWav(string path, List<byte> pcm)
        {
            using (var w = new BinaryWriter(File.Create(path)))
            {
                int dataLen = pcm.Count;
                w.Write(Encoding.ASCII.GetBytes("RIFF"));
                w.Write(36 + dataLen);
                w.Write(Encoding.ASCII.GetBytes("WAVE"));
                w.Write(Encoding.ASCII.GetBytes("fmt "));
                w.Write(16);
                w.Write((short)1);          // PCM
                w.Write((short)2);          // stereo
                w.Write(44100);
                w.Write(44100 * 4);         // byte rate
                w.Write((short)4);          // block align
                w.Write((short)16);         // bits per sample
                w.Write(Encoding.ASCII.GetBytes("data"));
                w.Write(dataLen);
                w.Write(pcm.ToArray());
            }
        }

        /// <summary>
        /// Sound of the converted song: the parts (rows as written to the .sap and .lz16) in the playback
        /// order of the layout. Intro segments play with their repeat counts, then the loop body plays
        /// <paramref name="loopPasses"/> times. The frame length is the module's (PAL or NTSC), and the
        /// updates of a frame are evenly spaced, as the module's player calls them. Rows with the phase
        /// reset flag also write STIMER on both POKEYs, as the players do.
        /// </summary>
        /// <param name="stereo">18-value rows (stereo module). Mono rows are written to both POKEYs.</param>
        /// <returns>Length in seconds.</returns>
        internal static double RenderSong(string path, List<byte[]> rows, SongLayout layout, int updatesPerFrame,
                                          bool ntsc, bool stereo, int loopPasses)
        {
            var asap = new ASAP();
            PokeyPair pk = asap.Pokeys;
            pk.Initialize(ntsc, true);
            int frameCycles = ntsc ? NtscFrameCycles : PalFrameCycles;
            int gap = frameCycles / updatesPerFrame;
            var pcm = new List<byte>();

            Action<Subsong> playPart = sub =>
            {
                for (int f = 0; f < sub.Length / updatesPerFrame; f++)
                {
                    pk.StartFrame();
                    for (int u = 0; u < updatesPerFrame; u++)
                    {
                        byte[] r = rows[sub.FirstFrame + f * updatesPerFrame + u];
                        int cycle = u * gap;
                        for (int reg = 0; reg < 9; reg++)
                        {
                            pk.Poke(reg, r[reg], cycle);
                            pk.Poke(0x10 | reg, stereo ? r[9 + reg] : r[reg], cycle);
                        }
                        if (r.Length > MonoSafe.FlagIndex && r[MonoSafe.FlagIndex] != 0)
                        {
                            pk.Poke(9, r[MonoSafe.FlagIndex], cycle);      // STIMER, both chips
                            pk.Poke(0x19, r[MonoSafe.FlagIndex], cycle);
                        }
                    }
                    AppendFrameAudio(pk, frameCycles, pcm);
                }
            };

            foreach (Segment seg in layout.Intro)
                for (int r = 0; r < seg.Repeat; r++)
                    playPart(layout.Subsongs[seg.Subsong]);
            for (int pass = 0; pass < loopPasses; pass++)
                foreach (Segment seg in layout.Loop)
                    for (int r = 0; r < seg.Repeat; r++)
                        playPart(layout.Subsongs[seg.Subsong]);

            WriteWav(path, pcm);
            return pcm.Count / 4 / 44100.0;
        }
    }
}

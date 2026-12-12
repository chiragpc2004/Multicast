// Integration harness: one producer and two file-backed "virtual output
// devices", each running on its own independent, drifting clock, driven by
// an event simulation (no real time). This is exactly the situation of two
// Bluetooth speakers fed from one capture stream.
//
//   producer : 48 000 Hz nominal, +30 ppm,  480-frame blocks (capture)
//   device A : 48 000 Hz nominal, +100 ppm, 512-frame blocks
//   device B : 44 100 Hz nominal, -150 ppm, 1024-frame blocks (different rate!)
//
// Channel L carries a 440 Hz tone (written to WAV so you can listen); channel
// R carries a timestamp ramp (input sample index / 48000, mod 1) so the true
// end-to-end latency of every output sample can be recovered exactly.
//
// Script:  t=0     both targets 60 ms
//          t=600   B trimmed +25 ms   (slow path: PI slews, no glitch)
//          t=900   A trimmed +150 ms  (fast path: hard resync)
//          t=1200  end
//
// Pass criteria (exit status 1 on failure) are printed at the end.
#define _POSIX_C_SOURCE 200809L
#include "mc_core.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#define SRC_NOM 48000.0
#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif
#define DURATION 1200.0

typedef struct {
    const char *name;
    double nominal, ppm, rate;
    uint32_t block;
    mc_consumer *c;
    uint64_t callbacks;
    // per-second latency accumulators
    double lat_sum, lat_min, lat_max; long lat_n;
    double lat_sec[(int)DURATION + 1];
    double jitter_sec[(int)DURATION + 1];
    double corr_sec[(int)DURATION + 1];
    FILE *wav; uint32_t wav_frames;
} device;

static void wav_header(FILE *f, uint32_t rate, uint32_t frames) {
    uint32_t data = frames * 2, riff = 36 + data, sub = 16, br = rate * 2;
    uint16_t fmt = 1, ch = 1, ba = 2, bits = 16;
    fseek(f, 0, SEEK_SET);
    fwrite("RIFF", 1, 4, f); fwrite(&riff, 4, 1, f); fwrite("WAVEfmt ", 1, 8, f);
    fwrite(&sub, 4, 1, f); fwrite(&fmt, 2, 1, f); fwrite(&ch, 2, 1, f);
    fwrite(&rate, 4, 1, f); fwrite(&br, 4, 1, f); fwrite(&ba, 2, 1, f); fwrite(&bits, 2, 1, f);
    fwrite("data", 1, 4, f); fwrite(&data, 4, 1, f);
}

int main(int argc, char **argv) {
    // usage: sim_two_clocks [outdir] [--no-drift] [--csv file]
    const char *outdir = "out";
    const char *csv_path = NULL;
    int no_drift = 0;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--no-drift")) no_drift = 1;
        else if (!strcmp(argv[i], "--csv") && i + 1 < argc) csv_path = argv[++i];
        else outdir = argv[i];
    }
    mkdir(outdir, 0755);

    const double src_ppm = 30e-6;
    const double src_rate = SRC_NOM * (1 + src_ppm);
    const uint32_t src_block = 480;

    static device dev[2];
    dev[0] = (device){ .name = "A", .nominal = 48000, .ppm = 100e-6, .block = 512 };
    dev[1] = (device){ .name = "B", .nominal = 44100, .ppm = -150e-6, .block = 1024 };

    mc_fanout *fan = mc_fanout_create();
    mc_consumer *list[2];
    for (int d = 0; d < 2; d++) {
        dev[d].rate = dev[d].nominal * (1 + dev[d].ppm);
        // The engine only knows NOMINAL rates — the drift is what it must discover.
        dev[d].c = mc_consumer_create(SRC_NOM, dev[d].nominal, 2.0, 60.0, 1e9);   // ns host clock
        if (no_drift) mc_consumer_set_drift_correction(dev[d].c, false);
        list[d] = dev[d].c;
        dev[d].lat_min = 1e9; dev[d].lat_max = -1e9;
        char path[512];
        snprintf(path, sizeof path, "%s/device_%s_%gHz.wav", outdir, dev[d].name, dev[d].nominal);
        dev[d].wav = fopen(path, "wb");
        if (dev[d].wav) wav_header(dev[d].wav, (uint32_t)dev[d].nominal, 0);
    }
    mc_fanout_set_routes(fan, list, 2);

    float src_l[4096], src_r[4096];
    float out_l[4096], out_r[4096];
    uint64_t src_blocks = 0, n_src = 0;
    int trimmed_b = 0, trimmed_a = 0;

    for (;;) {
        // A block is delivered once its last frame exists: at (k+1)·block / rate.
        double t_src = (double)(src_blocks + 1) * src_block / src_rate;
        double t_dev[2] = { (double)dev[0].callbacks * dev[0].block / dev[0].rate,
                            (double)dev[1].callbacks * dev[1].block / dev[1].rate };
        double t_next = t_src;
        int who = -1;
        for (int d = 0; d < 2; d++) if (t_dev[d] < t_next) { t_next = t_dev[d]; who = d; }
        if (t_next >= DURATION) break;

        if (!trimmed_b && t_next >= 600) { mc_consumer_set_target_ms(dev[1].c, 85.0); trimmed_b = 1; }
        if (!trimmed_a && t_next >= 900) { mc_consumer_set_target_ms(dev[0].c, 210.0); trimmed_a = 1; }

        if (who < 0) {
            // Sample n is captured at n / src_rate, so this block (ending at
            // n_src + block) is complete at t_src.
            for (uint32_t i = 0; i < src_block; i++) {
                uint64_t n = n_src + i;
                src_l[i] = 0.5f * (float)sin(2 * M_PI * 440.0 * (double)n / SRC_NOM);
                src_r[i] = (float)fmod((double)n / SRC_NOM, 1.0);
            }
            const float *ch[2] = { src_l, src_r };
            mc_fanout_write(fan, ch, 1, 2, src_block, (uint64_t)llround(t_src * 1e9));
            n_src += src_block;
            src_blocks++;
            continue;
        }

        device *D = &dev[who];
        float *out[2] = { out_l, out_r };
        mc_consumer_render(D->c, out, 2, D->block, (uint64_t)llround(t_next * 1e9));
        int sec = (int)t_next;
        for (uint32_t j = 0; j < D->block; j++) {
            double play = t_next + (double)j / D->rate;
            float ramp = out_r[j];
            // Skip samples whose interpolation window straddled the ramp wrap:
            // there the local slope is not the expected src/dst ratio.
            double slope = (j > 0) ? (double)out_r[j] - (double)out_r[j-1] : 1.0 / D->nominal;
            double slope2 = (j + 1 < D->block) ? (double)out_r[j+1] - (double)out_r[j] : 1.0 / D->nominal;
            double want = 1.0 / D->nominal;
            if (fabs(slope - want) > 0.05 * want || fabs(slope2 - want) > 0.05 * want) continue;
            if (ramp < 0.0001f || ramp > 0.9999f) continue;
            double idx_mod = (double)ramp * SRC_NOM;
            double k = floor((play * src_rate - idx_mod) / SRC_NOM);
            double n = k * SRC_NOM + idx_mod;
            double lat = play - n / src_rate;
            D->lat_sum += lat; D->lat_n++;
            if (lat < D->lat_min) D->lat_min = lat;
            if (lat > D->lat_max) D->lat_max = lat;
        }
        // Write ~20 s around start and around each trim for listening.
        if (D->wav && ((t_next < 20) || (t_next >= 595 && t_next < 615) || (t_next >= 895 && t_next < 915))) {
            int16_t pcm[4096];
            for (uint32_t j = 0; j < D->block; j++) {
                float v = out_l[j]; if (v > 1) v = 1; if (v < -1) v = -1;
                pcm[j] = (int16_t)lrintf(v * 32767.0f);
            }
            fwrite(pcm, 2, D->block, D->wav);
            D->wav_frames += D->block;
        }
        D->callbacks++;
        double t_after = (double)D->callbacks * D->block / D->rate;
        if ((int)t_after != sec || t_after >= DURATION) {
            mc_consumer_stats st;
            mc_consumer_get_stats(D->c, &st);
            D->lat_sec[sec] = D->lat_n ? 1000.0 * D->lat_sum / D->lat_n : NAN;
            D->jitter_sec[sec] = D->lat_n ? 1000.0 * (D->lat_max - D->lat_min) : NAN;
            D->corr_sec[sec] = st.correction_ppm;
            D->lat_sum = 0; D->lat_n = 0; D->lat_min = 1e9; D->lat_max = -1e9;
        }
    }

    for (int d = 0; d < 2; d++) if (dev[d].wav) { wav_header(dev[d].wav, (uint32_t)dev[d].nominal, dev[d].wav_frames); fclose(dev[d].wav); }

    if (csv_path) {
        FILE *csv = fopen(csv_path, "w");
        if (csv) {
            fprintf(csv, "t_s,latency_a_ms,latency_b_ms,correction_a_ppm,correction_b_ppm\n");
            for (int s = 0; s < (int)DURATION; s++)
                fprintf(csv, "%d,%.4f,%.4f,%.2f,%.2f\n", s, dev[0].lat_sec[s], dev[1].lat_sec[s],
                        dev[0].corr_sec[s], dev[1].corr_sec[s]);
            fclose(csv);
        }
    }
    if (no_drift) {
        printf("drift correction OFF: A-B at 60 s %.2f ms, 300 s %.2f ms, 599 s %.2f ms\n",
               dev[0].lat_sec[60] - dev[1].lat_sec[60], dev[0].lat_sec[300] - dev[1].lat_sec[300],
               dev[0].lat_sec[599] - dev[1].lat_sec[599]);
        mc_fanout_set_routes(fan, NULL, 0);
        for (int d = 0; d < 2; d++) mc_consumer_destroy(dev[d].c);
        mc_fanout_destroy(fan);
        return 0;
    }

    // ------------------------------------------------------------- report
    printf("  t(s)   latA(ms)  latB(ms)  A-B(ms)  corrA(ppm) corrB(ppm)\n");
    int marks[] = { 1, 5, 10, 30, 60, 120, 300, 599, 601, 605, 610, 615, 620, 630, 640, 899, 901, 905, 960, 1199 };
    for (size_t i = 0; i < sizeof marks / sizeof *marks; i++) {
        int s = marks[i];
        printf("%6d %9.3f %9.3f %8.3f %10.1f %10.1f\n", s, dev[0].lat_sec[s], dev[1].lat_sec[s],
               dev[0].lat_sec[s] - dev[1].lat_sec[s], dev[0].corr_sec[s], dev[1].corr_sec[s]);
    }

    // Expected corrections: consumer step must equal true src/dst rate ratio.
    double expA = ((1 + src_ppm) / (1 + dev[0].ppm) - 1) * 1e6;
    double expB = ((1 + src_ppm) / (1 + dev[1].ppm) - 1) * 1e6;

    int fail = 0;
    double worst1 = 0, worst2 = 0, worst3 = 0, worst_jit = 0, cerrA = 0, cerrB = 0;
    for (int s = 120; s < 600; s++) {
        double d = fabs(dev[0].lat_sec[s] - dev[1].lat_sec[s]); if (d > worst1) worst1 = d;
        for (int k = 0; k < 2; k++) if (dev[k].jitter_sec[s] > worst_jit) worst_jit = dev[k].jitter_sec[s];
        double ea = fabs(dev[0].corr_sec[s] - expA), eb = fabs(dev[1].corr_sec[s] - expB);
        if (ea > cerrA) cerrA = ea;
        if (eb > cerrB) cerrB = eb;
    }
    // Mean correction over a window = the controller's clock-ratio estimate;
    // the spread around it is the pitch wobble (1 ppm ≈ 0.0017 cents).
    double meanA = 0, meanB = 0;
    for (int s = 300; s < 600; s++) { meanA += dev[0].corr_sec[s]; meanB += dev[1].corr_sec[s]; }
    meanA /= 300; meanB /= 300;
    for (int s = 660; s < 900; s++) { double d = fabs((dev[1].lat_sec[s] - dev[0].lat_sec[s]) - 25.0); if (d > worst2) worst2 = d; }
    // A 60→210 ms, B 85 ms ⇒ A leads... A − B = 125 ms.
    for (int s = 960; s < 1200; s++) { double d = fabs((dev[0].lat_sec[s] - dev[1].lat_sec[s]) - 125.0); if (d > worst3) worst3 = d; }

    mc_consumer_stats sa, sb;
    mc_consumer_get_stats(dev[0].c, &sa);
    mc_consumer_get_stats(dev[1].c, &sb);

#define CRIT(ok, ...) do { printf("%s  ", (ok) ? "PASS" : "FAIL"); printf(__VA_ARGS__); printf("\n"); if (!(ok)) fail = 1; } while (0)
    printf("\n");
    CRIT(worst1 < 0.25, "aligned (120-600 s): worst |A-B| = %.3f ms (limit 0.25 ms ≈ 12 samples)", worst1);
    CRIT(worst2 < 0.5, "B +25 ms trim (660-900 s): worst error = %.3f ms", worst2);
    CRIT(worst3 < 0.5, "A +150 ms trim (960-1200 s): worst error vs expected 125 ms gap = %.3f ms", worst3);
    CRIT(fabs(meanA - expA) < 2 && fabs(meanB - expB) < 2,
         "drift estimate (mean 300-600 s): A %.1f ppm (true %.1f), B %.1f ppm (true %.1f)", meanA, expA, meanB, expB);
    CRIT(cerrA < 25 && cerrB < 25, "ratio wobble (120-600 s): max |c - true| A %.1f ppm, B %.1f ppm (limit 25 ppm ≈ 0.04 cents)", cerrA, cerrB);
    CRIT(sa.underruns == 0 && sb.underruns == 0, "underruns A=%llu B=%llu", (unsigned long long)sa.underruns, (unsigned long long)sb.underruns);
    CRIT(sa.overflow_frames == 0 && sb.overflow_frames == 0, "ring overflows A=%llu B=%llu frames",
         (unsigned long long)sa.overflow_frames, (unsigned long long)sb.overflow_frames);
    CRIT(sa.hard_resyncs == 1 && sb.hard_resyncs == 0, "hard resyncs A=%llu (expect 1, the +150 ms trim) B=%llu (expect 0)",
         (unsigned long long)sa.hard_resyncs, (unsigned long long)sb.hard_resyncs);
    printf("      absolute latency A %.3f ms (target 60 + 3-frame interpolation window)\n", dev[0].lat_sec[599]);
    CRIT(worst_jit < 0.2, "in-second latency jitter (120-600 s): %.3f ms", worst_jit);
    printf("      WAVs: %s/device_A_48000Hz.wav, %s/device_B_44100Hz.wav\n", outdir, outdir);

    mc_fanout_set_routes(fan, NULL, 0);
    for (int d = 0; d < 2; d++) mc_consumer_destroy(dev[d].c);
    mc_fanout_destroy(fan);
    return fail;
}

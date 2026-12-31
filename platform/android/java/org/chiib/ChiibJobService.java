package org.chiib;

import android.app.job.JobParameters;
import android.app.job.JobService;
import android.content.Context;
import android.content.res.AssetManager;
import android.os.PersistableBundle;

// Zero-AndroidX Android JobService for `chiib:capabilities` persistent
// background jobs. Runs native Odin (and headless Luau) handlers on a
// dedicated worker thread even when cold-started without `ChiibActivity`.
public class ChiibJobService extends JobService {
    public static final String EXTRA_JOB_ID = "chiib_job_id";
    public static final String EXTRA_PAYLOAD = "chiib_job_payload";

    static { System.loadLibrary("chiib_app"); }

    // Returns 0 = Success, 1 = Retry (reschedule with backoff), 2 = Failure.
    private static native int nativeRunBackgroundJob(
            Context appCtx, AssetManager assets, String id, String payload, int jobId);
    private static native void nativeCancelBackgroundJob(int jobId);

    @Override
    public boolean onStartJob(final JobParameters params) {
        if (params == null) return false;
        final int jobId = params.getJobId();
        final PersistableBundle extras = params.getExtras();
        final String id = (extras != null) ? extras.getString(EXTRA_JOB_ID, "") : "";
        final String payload = (extras != null) ? extras.getString(EXTRA_PAYLOAD, "") : "";
        final Context appCtx = getApplicationContext();
        final AssetManager assets = appCtx.getAssets();

        Thread worker = new Thread(() -> {
            int outcome = 2; // Failure
            try {
                outcome = nativeRunBackgroundJob(appCtx, assets, id, payload, jobId);
            } catch (Throwable t) {
                outcome = 2;
            }
            // outcome == 1 -> Retry with JobInfo backoff criteria.
            jobFinished(params, outcome == 1);
        }, "chiib-bg-job-" + jobId);
        worker.setDaemon(true);
        worker.start();
        return true;
    }

    @Override
    public boolean onStopJob(JobParameters params) {
        if (params != null) {
            nativeCancelBackgroundJob(params.getJobId());
        }
        return true; // request reschedule when preempted by OS
    }
}

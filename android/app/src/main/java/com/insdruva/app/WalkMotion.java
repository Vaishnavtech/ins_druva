package com.insdruva.app;

/** Combines a signed RoNIN prediction with evidence from the current 200 Hz sensor segment. */
final class WalkMotion {
    private final double stepLength;
    private final double[] periods = new double[3];
    private double vertical;
    private long trough, lastStep, quietSince, forwardSince, lastConfirmedRest;
    private int intervals;

    WalkMotion(double stepLength) {
        this.stepLength = stepLength;
    }

    void reset() {
        vertical = 0;
        trough = lastStep = quietSince = forwardSince = lastConfirmedRest = 0;
        intervals = 0;
    }

    void observe(long t, float[] frame) {
        // The synchronized acceleration is already level and still includes gravity.
        double az = frame[5] - 9.81;
        vertical += 0.10 * (az - vertical);
        boolean quiet = Math.hypot(frame[3], frame[4]) < 0.35 && Math.abs(az) < 0.35;
        if (!quiet) quietSince = 0;
        else if (quietSince == 0) quietSince = t;

        if (vertical < -0.45) trough = t;
        if (vertical < 0.65 || trough == 0 || t - trough > 700_000_000L) return;
        trough = 0;
        double period = (t - lastStep) * 1e-9;
        if (lastStep != 0 && period < 0.30) return;
        if (lastStep == 0 || period > 1.20) intervals = 0;
        else {
            periods[intervals % periods.length] = period;
            intervals++;
        }
        lastStep = t;
    }

    private double regularPeriod(long t) {
        if (intervals < periods.length) return 0;
        double mean = (periods[0] + periods[1] + periods[2]) / periods.length;
        if ((t - lastStep) * 1e-9 > 1.3 * mean) return 0;
        for (double p : periods) {
            if (Math.abs(p - mean) > 0.18 * mean) return 0;
        }
        return mean;
    }

    // Only the current increment changes. Previous fixes and the phone arrow are independent.
    void correct(long t, float[] velocity, Double facing) {
        double speed = Math.hypot(velocity[0], velocity[1]);
        if (quietSince != 0 && t - quietSince >= 450_000_000L) {
            lastConfirmedRest = t;
        }
        // Reject small residual velocity when the user handles a phone at rest.
        // A footfall or a convincing movement prediction releases the hold.
        if (lastConfirmedRest == t ||
                (lastConfirmedRest != 0 && lastStep <= lastConfirmedRest && speed < 0.4)) {
            velocity[0] = velocity[1] = 0;
            forwardSince = 0;
            return;
        }
        lastConfirmedRest = 0;
        double period = regularPeriod(t);
        if (period == 0 || speed < 0.4 || speed > 2.3) {
            forwardSince = 0;
            return;
        }
        // A regular step rhythm supplies a second speed estimate. Bound its influence
        // because a person's step length also changes with pace and carrying position.
        double stepSpeed = stepLength / period;
        double adjustment = Math.max(-0.20 * speed, Math.min(0.20 * speed, stepSpeed - speed));
        double correctedSpeed = speed + 0.5 * adjustment;
        double course = Math.atan2(velocity[0], velocity[1]);
        if (facing != null) {
            double error = Math.atan2(Math.sin(facing - course), Math.cos(facing - course));
            // Facing is useful while walking forward. Backsteps and side steps must
            // keep their signed course, even when the torso points the other way.
            double agreement = 1 - Math.abs(error) / Math.toRadians(60);
            if (agreement > 0) {
                if (forwardSince == 0) forwardSince = t;
                double ramp = Math.min(1, (t - forwardSince) * 1e-9);
                course += 0.5 * ramp * agreement * error;
            } else forwardSince = 0;
        }
        velocity[0] = (float) (correctedSpeed * Math.sin(course));
        velocity[1] = (float) (correctedSpeed * Math.cos(course));
    }
}

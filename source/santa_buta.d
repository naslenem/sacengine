module santa_buta;

import animations : AnimationState;
import christmas_hat : addButaHat;
import core.time : Duration;
import derelict.opengl : glActiveTexture, GL_TEXTURE0;
import dlib.image.color : Color4f;
import dlib.math;
import nttData : WizardTag;
import sacobject : RenderMode, SacObject;
import santa_buta_model;
import saxs : Saxs, createBoneMeshes;
import state : CreatureState, CreatureMovement, CreatureMode, ObjectState, updateAnimFactor;
import std.algorithm : among, clamp, min;
import std.math : abs, atan2;
import sxsk : Pose, maxNumBones;
import util : facingQuaternion;

private struct CostumeMesh(B) {
    B.BoneMesh[] meshes;
    B.Material[] lit, shadow, translucent;
    private B.Texture[] textures;

    void load(ref Saxs!B model, bool needsTransparency = false) {
        meshes = createBoneMeshes!B(model, Pose.init);
        foreach (ref part; model.bodyParts) {
            textures ~= part.texture;
            auto surface = B.makeMaterial(B.boneMaterialBackend);
            surface.diffuse = part.texture;
            surface.specular = Color4f(0.5f, 0.5f, 0.5f, 1);
            surface.roughness = 1.0f;
            surface.metallic = 0.08f;
            lit ~= surface;
            auto silhouette = B.makeMaterial(B.boneShadowBackend);
            silhouette.diffuse = part.texture;
            shadow ~= silhouette;
            if (needsTransparency) {
                auto ghost = B.makeMaterial(B.shadelessBoneMaterialBackend);
                ghost.depthWrite = false;
                ghost.blending = B.Blending.Transparent;
                ghost.diffuse = part.texture;
                translucent ~= ghost;
            }
        }
    }

    void draw(Vector3f position, Quaternionf rotation, Vector3f scale, Matrix4f[] pose,
        B.RenderContext rc, int wizardId = 0) {
        auto info = wizardId ? Vector4f(2.0f, wizardId >> 16, wizardId & 0xffff, 1.0f)
                             : Vector4f(0, 0, 0, 0);
        auto materials = rc.shadowMode ? shadow : lit;
        if (!materials.length) return;
        // Every part created by load has the same surface settings; only its
        // diffuse texture differs. Keep those settings and the skeleton bound
        // while drawing the parts in their original order.
        auto material = materials[0];
        material.bind(rc);
        scope(exit) material.unbind(rc);
        material.backend.setTransformationScaled(position, rotation, scale, rc);
        material.backend.setInformation(info);
        if (rc.shadowMode) B.boneShadowBackend.setPose(pose);
        else B.boneMaterialBackend.setPose(pose);
        glActiveTexture(GL_TEXTURE0);
        foreach (i, mesh; meshes) {
            textures[i].bind();
            mesh.render(rc);
        }
    }
}

private struct Placement {
    Vector3f position;
    Quaternionf rotation;
    Vector3f scale;
}

// Placement and gait of one mounted Buta. Every player's Buta keeps its own,
// so several sleighs can be drawn in the same frame.
private struct Ride(B) {
    int wizard;
    ulong lastUse;
    int lastFrame = -1;
    Vector3f lastPosition;
    float gait = 0;
    Placement riderPlacement, sleighPlacement;
    Placement[reindeerOffsets.length] deerPlacements;
    Matrix4f[][reindeerOffsets.length] deerPoses;
    Placement[2*reindeerOffsets.length] traces;
    size_t[reindeerOffsets.length] traceEnds;
    size_t traceCount;
    Matrix4f[maxNumBones] seated;
    bool prepared;
    ObjectState!B preparedWorld;
    Duration preparedTime;
    int preparedFrame, preparedAnimationFrame;
    AnimationState preparedAnimation;
    Vector3f preparedPosition;
    float preparedScale=0, preparedFacing=0, preparedSpeed=0, preparedTurn=0;
    bool preparedStandup;
}

struct SantaButaRig(B) {
    private CostumeMesh!B sleigh, rider, reindeer, trace;
    private Saxs!B riderModel;
    private SacObject!B jadugarr;
    private Matrix4f[1] still;
    private enum maxRides = 16;
    private Ride!B[] rides;
    private ulong uses;

    private ref Ride!B rideFor(int id) {
        ++uses;
        foreach (ref ride; rides)
            if (ride.wizard == id) { ride.lastUse = uses; return ride; }
        // A new game may reuse ids; the least recently drawn ride is replaced.
        size_t slot = rides.length;
        if (slot < maxRides) rides ~= Ride!B.init;
        else {
            slot = 0;
            foreach (i, ref ride; rides) if (ride.lastUse < rides[slot].lastUse) slot = i;
        }
        rides[slot] = Ride!B.init;
        rides[slot].wizard = id;
        rides[slot].lastUse = uses;
        return rides[slot];
    }

    bool loadCostume(SacObject!B buta) {
        if (buta.nttTag != WizardTag.ambassadorButa) return false;
        if (rider.meshes.length) return true;
        auto butaModel = buta.saxsi.saxs;
        if (buta.tag != "atub" || butaModel.bones.length != 30 ||
            (butaModel.bodyParts.length != 9 && butaModel.bodyParts.length != 13))
            return false;

        // Reuse the UVs from the first SAXS load. Its decoder prepares ring
        // data in place, so reading the same WAD entry again distorts the UVs.
        riderModel = butaModel;
        riderModel.bodyParts = butaModel.bodyParts.dup;
        foreach (i, ref part; riderModel.bodyParts) {
            auto original = part.texture.image;
            auto styled = santaCoat(original, i);
            if (styled !is original) part.texture = B.makeTexture(styled, false);
        }
        if (riderModel.bodyParts.length == 9) {
            riderModel.positions = butaModel.positions.dup;
            addButaHat(riderModel);
        }
        rider.load(riderModel, true);
        return true;
    }

    @property B.BoneMesh[] costumeMeshes() {
        return rider.meshes;
    }

    B.Material[] costumeMaterials(RenderMode mode, bool shadowMode) {
        if (shadowMode) return rider.shadow;
        return mode == RenderMode.opaque ? rider.lit : rider.translucent;
    }

    private bool loadMount() {
        if (jadugarr) return true;
        auto deer = SacObject!B.get(WizardTag.jadugarr);
        if (deer.tag != "rwnj" || deer.saxsi.saxs.bones.length != 32 ||
            deer.saxsi.saxs.bodyParts.length != 11 || !deer.animations[AnimationState.run].frames.length)
            return false;
        auto reindeerModel = deer.saxsi.saxs;
        reindeerModel.positions = reindeerModel.positions.dup;
        reindeerModel.bodyParts = reindeerModel.bodyParts.dup;
        santaReindeer(reindeerModel);
        auto sled = santaSleigh!B();
        auto rope = santaTrace!B();
        reindeer.load(reindeerModel);
        sleigh.load(sled);
        trace.load(rope);
        jadugarr = deer;
        still[0] = Matrix4f.identity();
        return true;
    }

    private static void prepareTrace(ref Ride!B ride, Vector3f start, Vector3f end, float scale) {
        auto middle = 0.5f*(start+end) - Vector3f(0, 0, 0.07f*scale);
        void segment(Vector3f a, Vector3f b) {
            auto delta = b-a;
            auto length = delta.length;
            if (length < 0.001f) return;
            auto rotation = rotationBetween(Vector3f(0, 0, 1), delta/length);
            ride.traces[ride.traceCount++] = Placement(a, rotation, Vector3f(scale, scale, length));
        }
        segment(start, middle);
        segment(middle, end);
    }

    // The mounted pose replaces the wizard's regular costume draw.
    bool drawMounted(SacObject!B buta, int id, Vector3f position, float scale, ref const CreatureState actor,
        AnimationState animation, int frame, ObjectState!B world, B.RenderContext rc) {
        if (actor.movement != CreatureMovement.onGround ||
            !actor.mode.among(CreatureMode.idle, CreatureMode.moving, CreatureMode.casting,
                CreatureMode.stationaryCasting, CreatureMode.castingMoving,
                CreatureMode.meleeMoving, CreatureMode.meleeAttacking)) {
            foreach (ref ride; rides) if (ride.wizard == id) ride.prepared = false;
            return false;
        }
        if (!loadMount()) return false;
        auto ride = &rideFor(id);
        with (*ride) {
            // Each shadow cascade and the main view use the same placement. The
            // presentation time also changes on frames between simulation ticks.
            if (!prepared || preparedWorld !is world || preparedTime != rc.time ||
                preparedFrame != world.frame ||
                preparedAnimation != animation || preparedAnimationFrame != frame ||
                preparedPosition != position || preparedScale != scale ||
                preparedFacing != actor.facing || preparedSpeed != actor.speed ||
                preparedTurn != actor.rotationSpeedCurrent || preparedStandup != world.fasterStandupTimes) {
                prepareMounted(*ride, buta, position, scale, actor, animation, frame, world);
                preparedWorld = world; preparedTime = rc.time;
                preparedFrame = world.frame;
                preparedAnimation = animation; preparedAnimationFrame = frame;
                preparedPosition = position; preparedScale = scale;
                preparedFacing = actor.facing; preparedSpeed = actor.speed;
                preparedTurn = actor.rotationSpeedCurrent; preparedStandup = world.fasterStandupTimes;
                prepared = true;
            }
            rider.draw(riderPlacement.position, riderPlacement.rotation, riderPlacement.scale,
                seated[0..riderModel.bones.length], rc, id);
            sleigh.draw(sleighPlacement.position, sleighPlacement.rotation, sleighPlacement.scale, still[], rc);
            size_t firstTrace = 0;
            foreach (i, placement; deerPlacements) {
                reindeer.draw(placement.position, placement.rotation, placement.scale, deerPoses[i], rc);
                foreach (j; firstTrace..traceEnds[i]) {
                    auto part = traces[j];
                    trace.draw(part.position, part.rotation, part.scale, still[], rc);
                }
                firstTrace = traceEnds[i];
            }
        }
        return true;
    }

    private void prepareMounted(ref Ride!B ride, SacObject!B buta, Vector3f position, float scale,
        ref const CreatureState actor, AnimationState animation, int frame, ObjectState!B world) {
        with (ride) {
            auto yaw = facingQuaternion(actor.facing);
            auto fore = yaw.rotate(Vector3f(0, 1.22f*scale, 0));
            auto front = position+fore, back = position-fore;
            float pitch = 0;
            if (world.isOnGround(front) && world.isOnGround(back)) {
                pitch = clamp(atan2(world.getGroundHeight(front)-world.getGroundHeight(back), 2.44f*scale),
                    -0.33f, 0.33f);
            }
            auto tilt = yaw * rotationQuaternion(Axis.x, pitch);
            auto scale3 = Vector3f(scale, scale, scale);

            auto run = jadugarr.animations[AnimationState.run].frames;
            if (world.frame < lastFrame || world.frame-lastFrame > 60) {
                gait = 0;
            } else if (lastFrame != world.frame) {
                auto distance = (position.xy-lastPosition.xy).length;
                if (distance < 2.5f*scale) {
                    auto ticks = world.frame-lastFrame;
                    auto turnDistance = 1.8f*scale*abs(actor.rotationSpeedCurrent)*ticks;
                    // Scale with travel and turns, up to the original animation rate.
                    enum float distancePerCycle = 12.0f;
                    auto nativeAdvance = cast(float)ticks/(updateAnimFactor*run.length);
                    gait += min((distance + turnDistance)/(distancePerCycle*scale), nativeAdvance);
                    gait -= cast(int)gait;
                }
            }
            lastFrame = world.frame;
            lastPosition = position;

            // While the runners slide, Buta stays seated. Casting uses the pose
            // chosen by the actual wizard, including cast animations on the move.
            auto upper = animation.among(AnimationState.run, AnimationState.walk)
                ? buta.animations[AnimationState.stance1].frames[(world.frame/updateAnimFactor) %
                    buta.animations[AnimationState.stance1].frames.length]
                : buta.getRenderFrame(animation, frame, world.fasterStandupTimes);
            auto matrices = seated[0..riderModel.bones.length];
            santaSeatedPose(riderModel, upper, matrices);
            riderPlacement = Placement(position + tilt.rotate(Vector3f(0, 0, santaSeatLift*scale)), tilt, scale3);
            sleighPlacement = Placement(position, tilt, scale3);

            bool trotting = abs(actor.speed) > 0.10f || abs(actor.rotationSpeedCurrent) > 0.008f;
            auto cycle = trotting ? run : jadugarr.animations[AnimationState.stance1].frames;
            float size = scale*reindeerScale;
            Vector3f[2] drawFrom;
            traceCount = 0;
            foreach (i, side; [-1.0f, 1.0f])
                drawFrom[i] = position + tilt.rotate(scale*sleighHitch(side));
            foreach (i, offset; reindeerOffsets) {
                auto deerPosition = position + yaw.rotate(scale*offset);
                if (world.isOnGround(deerPosition)) deerPosition.z = world.getGroundHeight(deerPosition);
                size_t phase = trotting ? cast(size_t)((gait + 0.23f*i)*cycle.length)
                                        : world.frame/updateAnimFactor + 11*i;
                auto pose = cycle[phase % cycle.length].matrices;
                deerPlacements[i] = Placement(deerPosition, yaw, Vector3f(size, size, size));
                deerPoses[i] = pose;
                auto side = i%2 == 0 ? -1.0f : 1.0f;
                auto rearHitch = deerPosition + yaw.rotate(size*reindeerHitch(side, false, pose));
                prepareTrace(ride, drawFrom[i%2], rearHitch, scale);
                drawFrom[i%2] = deerPosition + yaw.rotate(size*reindeerHitch(side, true, pose));
                traceEnds[i] = traceCount;
            }
        }
    }
}

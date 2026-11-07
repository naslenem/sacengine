module santa_buta;

import animations : AnimationState;
import christmas_hat : addButaHat;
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

    void load(ref Saxs!B model, bool needsTransparency = false) {
        meshes = createBoneMeshes!B(model, Pose.init);
        foreach (ref part; model.bodyParts) {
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
        foreach (i, material; materials) {
            material.bind(rc);
            material.backend.setTransformationScaled(position, rotation, scale, rc);
            material.backend.setInformation(info);
            if (rc.shadowMode) B.boneShadowBackend.setPose(pose);
            else B.boneMaterialBackend.setPose(pose);
            meshes[i].render(rc);
            material.unbind(rc);
        }
    }
}

struct SantaButaRig(B) {
    private CostumeMesh!B sleigh, rider, reindeer, trace;
    private Saxs!B riderModel;
    private SacObject!B jadugarr;
    private Matrix4f[1] still;
    private int lastWizard, lastFrame = -1;
    private Vector3f lastPosition;
    private float gait = 0;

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

    private void drawTrace(Vector3f start, Vector3f end, float scale, B.RenderContext rc) {
        auto middle = 0.5f*(start+end) - Vector3f(0, 0, 0.07f*scale);
        void segment(Vector3f a, Vector3f b) {
            auto delta = b-a;
            auto length = delta.length;
            if (length < 0.001f) return;
            auto rotation = rotationBetween(Vector3f(0, 0, 1), delta/length);
            trace.draw(a, rotation, Vector3f(scale, scale, length), still[], rc);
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
                CreatureMode.meleeMoving, CreatureMode.meleeAttacking))
            return false;
        if (!loadMount()) return false;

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
        if (lastWizard != id || world.frame < lastFrame || world.frame-lastFrame > 60) {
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
        lastWizard = id;
        lastFrame = world.frame;
        lastPosition = position;

        // While the runners slide, Buta stays seated. Casting uses the pose
        // chosen by the actual wizard, including cast animations on the move.
        auto upper = animation.among(AnimationState.run, AnimationState.walk)
            ? buta.animations[AnimationState.stance1].frames[(world.frame/updateAnimFactor) %
                buta.animations[AnimationState.stance1].frames.length]
            : buta.getRenderFrame(animation, frame, world.fasterStandupTimes);
        Matrix4f[maxNumBones] seated;
        auto matrices = seated[0..riderModel.bones.length];
        santaSeatedPose(riderModel, upper, matrices);
        rider.draw(position + tilt.rotate(Vector3f(0, 0, santaSeatLift*scale)),
            tilt, scale3, matrices, rc, id);
        sleigh.draw(position, tilt, scale3, still[], rc);

        bool trotting = abs(actor.speed) > 0.10f || abs(actor.rotationSpeedCurrent) > 0.008f;
        auto cycle = trotting ? run : jadugarr.animations[AnimationState.stance1].frames;
        float size = scale*reindeerScale;
        Vector3f[2] drawFrom;
        foreach (i, side; [-1.0f, 1.0f])
            drawFrom[i] = position + tilt.rotate(scale*sleighHitch(side));
        foreach (i, offset; reindeerOffsets) {
            auto deerPosition = position + yaw.rotate(scale*offset);
            if (world.isOnGround(deerPosition)) deerPosition.z = world.getGroundHeight(deerPosition);
            size_t phase = trotting ? cast(size_t)((gait + 0.23f*i)*cycle.length)
                                    : world.frame/updateAnimFactor + 11*i;
            auto pose = cycle[phase % cycle.length].matrices;
            reindeer.draw(deerPosition, yaw, Vector3f(size, size, size), pose, rc);
            auto side = i%2 == 0 ? -1.0f : 1.0f;
            auto rearHitch = deerPosition + yaw.rotate(size*reindeerHitch(side, false, pose));
            drawTrace(drawFrom[i%2], rearHitch, scale, rc);
            drawFrom[i%2] = deerPosition + yaw.rotate(size*reindeerHitch(side, true, pose));
        }
        return true;
    }
}

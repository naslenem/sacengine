module santa_buta_model;

import dlib.image : SuperImage;
import dlib.image.color : Color4f;
import dlib.math;
import dlib.math.portable;
import saxs : Bone, BodyPart, Position, Saxs, Vertex;
import sxsk : Pose, maxNumBones;
import util : Transformation, makeOnePixelImage;
import std.algorithm : clamp, max;
import std.math : cos, sin;

enum float santaSeatLift = 0.18f;
enum float reindeerScale = 0.72f;
enum Vector3f[4] reindeerOffsets = [
    Vector3f(-0.88f, 3.02f, 0), Vector3f(0.88f, 3.02f, 0),
    Vector3f(-0.88f, 5.24f, 0), Vector3f(0.88f, 5.24f, 0),
];

Vector3f sleighHitch(float side) {
    return Vector3f(side * 0.65f, 1.55f, 0.49f);
}

Vector3f reindeerHitch(float side, bool front, Matrix4f[] pose) {
    // Front breast strap and rear traces follow the horse's animated torso.
    return Vector3f(side * 0.38f, front ? 0.57f : -0.66f, -0.14f) * pose[front ? 1 : 24];
}

void santaSeatedPose(B)(ref const Saxs!B rider, ref const Pose upper, scope Matrix4f[] result) {
    // Retain Buta's upper body (including his real casting pose). Change only
    // the thighs and knees to keep his legs on the footboard while travelling.
    Transformation[maxNumBones] transforms;
    transforms[0] = Transformation(Quaternionf.identity(), Vector3f(0, 0, 0));
    auto displacement = Vector3f(upper.matrices[0].arrayof[12..15]);
    foreach (i, ref bone; rider.bones) {
        Quaternionf rotation = upper.rotations[i];
        if (i == 24 || i == 27) rotation = rotationQuaternion(Axis.x, 1.30f);
        if (i == 25 || i == 28) rotation = rotationQuaternion(Axis.x, -1.16f);
        if (i == 26 || i == 29) rotation = Quaternionf.identity();
        transforms[i] = transforms[bone.parent] * Transformation(rotation, bone.position);
        auto placed = transforms[i];
        placed.offset += displacement;
        result[i] = placed.getMatrix4f();
    }
}

SuperImage santaCoat(SuperImage source, size_t part) {
    if (part != 0 && part != 1 && part != 3 && part != 4 && part != 5) return source;
    if (source.bitDepth != 8 || source.channels < 3) return source;
    auto result = source.dup;
    auto pixels = result.data;
    foreach (y; 0..source.height) {
        float v = (y + 0.5f) / source.height;
        foreach (x; 0..source.width) {
            size_t offset = (cast(size_t)y * source.width + x) * source.channels;
            auto r = pixels[offset], g = pixels[offset + 1], b = pixels[offset + 2];
            if ((part == 0 && (v < 0.17f || (r > 1.15f*g && g > 1.55f*b))) ||
                ((part == 4 || part == 5) && v >= 0.70f)) continue;
            float u = (x + 0.5f) / source.width;
            float shade = (0.36f*r + 0.43f*g + 0.21f*b) / 255.0f;
            Vector3f tint;
            if (part == 1 || part == 3) {
                tint = Vector3f(24, 19, 23) + shade * Vector3f(57, 47, 48);
            } else if ((part == 0 && ((v >= 0.174f && v < 0.245f) || (v > 0.79f && v < 0.872f))) ||
                ((part == 4 || part == 5) && v > 0.57f)) {
                tint = Vector3f(160, 152, 141) + shade * Vector3f(93, 95, 97);
            } else if (part == 0 && v >= 0.64f && v < 0.727f) {
                auto gold = u > 0.447f && u < 0.553f &&
                    (u < 0.464f || u > 0.536f || v < 0.655f || v > 0.712f);
                tint = gold ? Vector3f(206, 133, 42) + shade * Vector3f(48, 65, 51)
                            : Vector3f(20, 13, 19) + shade * Vector3f(52, 40, 42);
            } else {
                tint = Vector3f(116, 12, 26) + shade * Vector3f(127, 35, 40);
            }
            foreach (i; 0..3) pixels[offset + i] = cast(ubyte)tint[i];
        }
    }
    return result;
}

private struct PartBuilder(B) {
    Saxs!B* model;
    int bone;
    BodyPart!B part;

    this(ref Saxs!B model, Color4f color, int bone = 0) {
        this.model = &model;
        this.bone = bone;
        part.texture = B.makeTexture(makeOnePixelImage(color), false);
    }

    uint vertex(Vector3f point, Vector3f normal, Vector2f uv) {
        auto index = cast(int)model.positions.length;
        model.positions ~= Position(bone, point, 1.0f, normal);
        auto number = cast(uint)part.vertices.length;
        part.vertices ~= Vertex([index], uv);
        return number;
    }

    void quad(Vector3f a, Vector3f b, Vector3f c, Vector3f d) {
        auto normal = cross(b-a, c-a).normalized();
        auto start = vertex(a, normal, Vector2f(0, 0));
        vertex(b, normal, Vector2f(1, 0));
        vertex(c, normal, Vector2f(1, 1));
        vertex(d, normal, Vector2f(0, 1));
        part.faces ~= [start, start+1, start+2];
        part.faces ~= [start, start+2, start+3];
    }

    void box(Vector3f low, Vector3f high) {
        auto a = low;
        auto b = Vector3f(high.x, low.y, low.z);
        auto c = Vector3f(high.x, high.y, low.z);
        auto d = Vector3f(low.x, high.y, low.z);
        auto rise = Vector3f(0, 0, high.z - low.z);
        quad(a, d, c, b);
        quad(a+rise, b+rise, c+rise, d+rise);
        quad(a, b, b+rise, a+rise);
        quad(b, c, c+rise, b+rise);
        quad(c, d, d+rise, c+rise);
        quad(d, a, a+rise, d+rise);
    }

    void tube(Vector3f start, Vector3f end, float baseRadius, float endRadius, int sides = 8) {
        auto direction = (end-start).normalized();
        auto right = cross(direction, direction.z*direction.z < 0.8f
            ? Vector3f(0, 0, 1) : Vector3f(0, 1, 0)).normalized();
        auto up = cross(direction, right);
        auto first = cast(uint)part.vertices.length;
        foreach (i; 0..sides+1) {
            float u = cast(float)i/sides;
            float angle = 2.0f*pi!float*u;
            auto radial = cos(angle)*right + sin(angle)*up;
            vertex(start + baseRadius*radial, radial, Vector2f(u, 0));
            vertex(end + endRadius*radial, radial, Vector2f(u, 1));
        }
        foreach (i; 0..sides) {
            auto a = first + cast(uint)(i*2);
            auto b = a+2;
            part.faces ~= [a, b, b+1];
            part.faces ~= [a, b+1, a+1];
        }
    }

    void chain(scope const Vector3f[] points, float base, float tip) {
        foreach (i; 1..points.length) {
            auto t0 = cast(float)(i-1)/(points.length-1);
            auto t1 = cast(float)i/(points.length-1);
            tube(points[i-1], points[i], base + (tip-base)*t0, base + (tip-base)*t1);
        }
    }

    void finish() {
        model.bodyParts ~= part;
    }
}

Saxs!B santaSleigh(B)() {
    auto model = Saxs!B(1, 1, [Bone(Vector3f(0, 0, 0), 0)]);
    auto body = PartBuilder!B(model, Color4f(0.73f, 0.035f, 0.07f, 1));
    auto gold = PartBuilder!B(model, Color4f(0.93f, 0.61f, 0.19f, 1));
    auto iron = PartBuilder!B(model, Color4f(0.24f, 0.14f, 0.12f, 1));
    auto seat = PartBuilder!B(model, Color4f(0.36f, 0.026f, 0.073f, 1));
    auto trim = PartBuilder!B(model, Color4f(0.94f, 0.90f, 0.82f, 1));
    auto green = PartBuilder!B(model, Color4f(0.027f, 0.46f, 0.31f, 1));
    auto blue = PartBuilder!B(model, Color4f(0.15f, 0.46f, 0.74f, 1));

    body.box(Vector3f(-0.87f, -1.66f, 0.27f), Vector3f(0.87f, 1.31f, 0.36f));
    body.box(Vector3f(-0.85f, -1.66f, 0.35f), Vector3f(0.85f, -1.56f, 0.96f));
    body.box(Vector3f(-0.83f, 1.27f, 0.35f), Vector3f(0.83f, 1.36f, 0.59f));
    seat.box(Vector3f(-0.75f, -0.79f, 0.35f), Vector3f(0.75f, 0.02f, 0.62f));
    seat.box(Vector3f(-0.76f, -0.91f, 0.35f), Vector3f(0.76f, -0.77f, 1.04f));
    trim.box(Vector3f(-0.76f, -0.92f, 1.035f), Vector3f(0.76f, -0.76f, 1.10f));
    gold.box(Vector3f(-0.92f, 1.40f, 0.43f), Vector3f(0.92f, 1.56f, 0.52f));

    const profile = [
        Vector2f(-1.66f, 0.99f), Vector2f(-1.27f, 0.95f), Vector2f(-0.67f, 0.71f),
        Vector2f(0.04f, 0.59f), Vector2f(0.72f, 0.60f), Vector2f(1.14f, 0.69f),
        Vector2f(1.36f, 0.86f),
    ];
    foreach (side; [-1.0f, 1.0f]) {
        auto x = side*0.87f, inside = side*0.78f;
        Vector3f[] rim;
        foreach (point; profile) rim ~= Vector3f(x, point.x, point.y);
        foreach (i; 1..rim.length) {
            auto a = rim[i-1], b = rim[i];
            auto c = Vector3f(x, b.y, 0.35f), d = Vector3f(x, a.y, 0.35f);
            if (side > 0) {
                body.quad(a, d, c, b);
                body.quad(Vector3f(inside, b.y, b.z), Vector3f(inside, b.y, c.z),
                    Vector3f(inside, a.y, d.z), Vector3f(inside, a.y, a.z));
            } else {
                body.quad(b, c, d, a);
                body.quad(Vector3f(inside, a.y, a.z), Vector3f(inside, a.y, d.z),
                    Vector3f(inside, b.y, c.z), Vector3f(inside, b.y, b.z));
            }
            if (side > 0) body.quad(a, b, Vector3f(inside, b.y, b.z), Vector3f(inside, a.y, a.z));
            else body.quad(b, a, Vector3f(inside, a.y, a.z), Vector3f(inside, b.y, b.z));
        }
        gold.chain(rim, 0.042f, 0.042f);
        auto rx = side*0.72f;
        gold.chain([Vector3f(rx, -1.84f, 0.15f), Vector3f(rx, -1.53f, 0.08f),
            Vector3f(rx, 0.89f, 0.08f), Vector3f(rx, 1.32f, 0.16f),
            Vector3f(rx, 1.63f, 0.36f), Vector3f(rx, 1.68f, 0.62f),
            Vector3f(rx, 1.55f, 0.70f)], 0.052f, 0.052f);
        foreach (y; [-1.29f, 0.85f])
            iron.tube(Vector3f(rx, y, 0.09f), Vector3f(rx*0.84f, y+0.12f, 0.32f), 0.060f, 0.065f);
    }

    void gift(ref PartBuilder!B paper, Vector3f origin, Vector3f size) {
        auto top = origin + size;
        paper.box(origin, top);
        float x = origin.x + 0.5f*size.x, y = origin.y + 0.5f*size.y;
        gold.box(Vector3f(x-0.035f, origin.y-0.004f, top.z-0.008f),
            Vector3f(x+0.035f, top.y+0.004f, top.z+0.012f));
        gold.box(Vector3f(origin.x-0.004f, y-0.033f, top.z-0.007f),
            Vector3f(top.x+0.004f, y+0.033f, top.z+0.016f));
        gold.tube(Vector3f(x-0.11f, y, top.z+0.08f), Vector3f(x, y, top.z), 0.030f, 0.022f);
        gold.tube(Vector3f(x+0.11f, y, top.z+0.08f), Vector3f(x, y, top.z), 0.030f, 0.022f);
    }
    gift(green, Vector3f(-0.69f, -1.51f, 0.36f), Vector3f(0.50f, 0.54f, 0.47f));
    gift(blue, Vector3f(0.19f, -1.49f, 0.36f), Vector3f(0.50f, 0.48f, 0.56f));
    gift(trim, Vector3f(-0.22f, -1.43f, 0.37f), Vector3f(0.38f, 0.40f, 0.31f));
    body.finish();
    gold.finish();
    iron.finish();
    seat.finish();
    trim.finish();
    green.finish();
    blue.finish();
    return model;
}

Saxs!B santaTrace(B)() {
    auto model = Saxs!B(1, 1, [Bone(Vector3f(0, 0, 0), 0)]);
    auto rope = PartBuilder!B(model, Color4f(0.77f, 0.36f, 0.09f, 1));
    rope.tube(Vector3f(0, 0, 0), Vector3f(0, 0, 1), 0.024f, 0.024f, 6);
    rope.finish();
    return model;
}

void santaReindeer(B)(ref Saxs!B model) {
    // The original Jadugarr's whip is its own mesh.
    model.bodyParts.length = 10;
    auto horn = PartBuilder!B(model, Color4f(0.77f, 0.48f, 0.23f, 1), 16);
    auto tip = PartBuilder!B(model, Color4f(0.93f, 0.73f, 0.41f, 1), 16);
    auto red = PartBuilder!B(model, Color4f(0.72f, 0.04f, 0.085f, 1), 16);
    auto strap = PartBuilder!B(model, Color4f(0.57f, 0.026f, 0.065f, 1), 24);
    auto buckle = PartBuilder!B(model, Color4f(0.97f, 0.66f, 0.16f, 1), 24);
    foreach (side; [-1.0f, 1.0f]) {
        auto root = Vector3f(side*0.135f, -0.012f, 0.05f);
        auto fork = Vector3f(side*0.31f, -0.10f, 0.36f);
        auto crown = Vector3f(side*0.44f, -0.19f, 0.57f);
        horn.chain([root, Vector3f(side*0.22f, -0.05f, 0.19f), fork, crown], 0.057f, 0.033f);
        tip.tube(crown, Vector3f(side*0.52f, -0.22f, 0.76f), 0.034f, 0.003f);
        tip.chain([fork, Vector3f(side*0.44f, 0.02f, 0.45f),
            Vector3f(side*0.51f, 0.11f, 0.61f)], 0.039f, 0.003f);
        tip.chain([crown, Vector3f(side*0.59f, -0.13f, 0.62f),
            Vector3f(side*0.65f, -0.07f, 0.73f)], 0.026f, 0.003f);
        red.tube(root, root + Vector3f(side*0.053f, -0.027f, 0.088f), 0.067f, 0.064f);
        buckle.box(Vector3f(side*0.39f-0.06f, -0.53f, -0.25f),
            Vector3f(side*0.39f+0.06f, -0.41f, -0.10f));
    }
    foreach (i; 0..16) {
        auto a = 2.0f*pi!float*i/16;
        auto b = 2.0f*pi!float*(i+1)/16;
        auto p = Vector3f(0.405f*cos(a), -0.49f, -0.07f + 0.37f*sin(a));
        auto q = Vector3f(0.405f*cos(b), -0.49f, -0.07f + 0.37f*sin(b));
        auto width = Vector3f(0, 0.12f, 0);
        strap.quad(q, p, p+width, q+width);
    }
    horn.finish();
    tip.finish();
    red.finish();
    strap.finish();
    buckle.finish();
}

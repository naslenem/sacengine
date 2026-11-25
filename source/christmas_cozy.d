// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

module christmas_cozy;

import dagon.graphics.environment : Environment;
import dlib.image.color : Color4f;
import levl : Tileset;
import std.algorithm : max;

// All controls belong to the local renderer. No change to sun direction,
// fog distance, collision, visibility, simulation clocks or network settings.
struct CozyWinterLook {
    float ground=0.95f;
    float flakes=1.0f;
    float lamps=3.0f;
    float leafFrost=0.48f;
    float sunMix=0.85f;
    float sunScale=1.0f;
    float ambientMix=0.35f;
    float ambientScale=0.95f;
    float fogMix=0.3f;
    Color4f sunTint=Color4f(1.0f,0.82f,0.6f,1.0f);
    Color4f ambientTint=Color4f(0.7f,0.78f,1.2f,1.0f);
    Color4f fogTint=Color4f(0.8f,0.79f,1.05f,1.0f);
    Color4f flakeTint=Color4f(0.9f,0.94f,1.0f,1.0f);
}

CozyWinterLook cozyWinterLook(int variant=2) {
    CozyWinterLook look;
    if(variant==0) {
        look.ground=look.flakes=look.lamps=0;look.leafFrost=.75f;
        look.sunMix=look.ambientMix=look.fogMix=0;look.sunScale=look.ambientScale=1;
    } else if(variant==1) {
        look.ground=1.0f;
        look.flakes=1.0f;
        look.lamps=2.5f;
        look.leafFrost=0.42f;
        look.sunMix=0.8f;
        look.sunScale=1.2f;
        look.ambientMix=0.25f;
        look.ambientScale=0.95f;
        look.fogMix=0.2f;
        look.sunTint=Color4f(1.0f,0.86f,0.66f,1.0f);
        look.ambientTint=Color4f(0.8f,0.88f,1.1f,1.0f);
        look.fogTint=Color4f(1.0f,0.92f,0.8f,1.0f);
        look.flakeTint=Color4f(0.98f,0.97f,0.94f,1.0f);
    }
    return look;
}

private Color4f tintLuminance(Color4f original,Color4f tint,float amount,float scale=1) {
    float oldY=.2126f*original.r+.7152f*original.g+.0722f*original.b;
    float targetY=.2126f*tint.r+.7152f*tint.g+.0722f*tint.b;
    float normalization=oldY/max(.0001f,targetY);
    return Color4f(scale*(original.r*(1-amount)+tint.r*normalization*amount),
        scale*(original.g*(1-amount)+tint.g*normalization*amount),
        scale*(original.b*(1-amount)+tint.b*normalization*amount),original.a);
}

void applyCozyWinterAtmosphere(Environment environment,Tileset realm,CozyWinterLook look) {
    float warmth=realm==Tileset.pyro?.65f:realm==Tileset.stratos?.85f:1.0f;
    environment.sunColor=tintLuminance(environment.sunColor,look.sunTint,look.sunMix*warmth);
    environment.sunEnergy*=look.sunScale;
    environment.ambientConstant=tintLuminance(environment.ambientConstant,look.ambientTint,look.ambientMix,look.ambientScale);
    environment.fogColor=tintLuminance(environment.fogColor,look.fogTint,look.fogMix);
}

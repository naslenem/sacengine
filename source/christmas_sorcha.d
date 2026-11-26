// Sorcha's Christmas outfit for the local theme (--local-christmas only).
// Purely visual: the outfit is painted onto private copies of the original
// textures, choosing each region by where the texel sits on the body, and a
// few fur cuffs are built from the model's own skinned vertices, so they
// follow every animation. Only the original Sorcha model (32 bones, 9 body
// parts) is changed; game data and the simulation are untouched.
module christmas_sorcha;

import dlib.image : SuperImage, image;
import dlib.math;
import saxs : Saxs, BodyPart, Position, Vertex;
import std.algorithm : canFind, clamp, count, max, min, sort;
import std.math : abs, floor, sin;

// Rest pose of the original skeleton: z up, +y is the front, +x is Sorcha's
// right side. Heights and widths below were read from that pose.
private enum size_t torso=0, head=2, rightArm=4, leftArm=5;
private enum size_t stockingLeg=1; // +x: on the viewer's left in a front view, as in the reference
private enum size_t bareLeg=3;
private enum float centre=0.007f;                      // x of the body's centre line
private enum float thighRim=-0.085f;                   // fur around the tops of the thighs (torso texture)
private enum float kneeHeight=-0.44f;                  // fur at the tops of the boots: the ring strip nearest this height
private enum float cuffReach=0.52f;                    // sleeve cuffs: the ring strip nearest this |x| (the original bracelets)
private enum float beltTop=0.178f, beltBottom=0.128f;
private enum float turbanBottom=0.725f, turbanTop=0.98f; // headband under the hat, above the eyes

private bool isOriginalSorcha(B)(ref Saxs!B model){
	return model.bones.length==32 && model.bodyParts.length==9;
}

private Vector3f[] restJoints(B)(ref Saxs!B model){
	auto joints=new Vector3f[](model.bones.length);
	foreach(i,ref bone;model.bones) joints[i]=i?joints[bone.parent]+bone.position:Vector3f(0,0,0);
	return joints;
}

private Vector3f restPosition(B)(ref Saxs!B model,const Vector3f[] joints,ref const Vertex vertex){
	auto p=Vector3f(0,0,0);
	foreach(k;vertex.indices){
		auto q=&model.positions[k];
		p+=q.weight*(joints[q.bone]+q.offset);
	}
	return p;
}

private Vector3f restNormal(B)(ref Saxs!B model,ref const Vertex vertex){
	auto n=Vector3f(0,0,0);
	foreach(k;vertex.indices) n+=model.positions[k].weight*model.positions[k].normal;
	return n;
}

// Limbs are rings of vertices, one texture row per ring. Returns the rows
// (texture v) of the strip between two neighbouring rings whose rest-pose
// `measure` is closest to `target`; fur is painted and raised on that strip.
private float[2] ringStrip(B)(ref Saxs!B model,const Vector3f[] joints,size_t part,
	float delegate(Vector3f) measure,float target){
	auto vertices=model.bodyParts[part].vertices;
	float[] rings;
	foreach(ref v;vertices)
		if(!rings.canFind(v.uv.y) && vertices.count!((ref w)=>w.uv.y==v.uv.y)>=6) rings~=v.uv.y;
	rings.sort();
	float[2] best=[2,2];
	float bestDistance=float.infinity;
	foreach(k;1..rings.length){
		float sum=0; int n;
		foreach(ref v;vertices) if(v.uv.y==rings[k-1] || v.uv.y==rings[k]){ sum+=measure(restPosition(model,joints,v)); ++n; }
		if(!n || abs(sum/n-target)>=bestDistance) continue;
		bestDistance=abs(sum/n-target);
		best=[rings[k-1],rings[k]];
	}
	return best;
}
private float height(Vector3f p){ return p.z; }
private float reach(Vector3f p){ return abs(p.x); }
private float[2] furStrip(B)(ref Saxs!B model,const Vector3f[] joints,size_t part){
	if(part==stockingLeg || part==bareLeg) return ringStrip(model,joints,part,(Vector3f p)=>height(p),kneeHeight);
	return ringStrip(model,joints,part,(Vector3f p)=>reach(p),cuffReach);
}

private float hash(int x,int y,int z){
	uint h=cast(uint)x*374761393u+cast(uint)y*668265263u+cast(uint)z*2246822519u;
	h=(h^(h>>13))*1274126177u;
	h^=h>>16;
	return (h&0xffff)/65535.0f;
}

// Smooth, irregular edge offset in [-1,1] for trims.
private float wobble(Vector3f p){
	return 0.5f*sin(61*p.x+47*p.y)+0.3f*sin(89*p.y-53*p.x+17*p.z)+0.2f*sin(131*(p.x+p.y));
}

private bool isSkin(int r,int g,int b){ return r>100 && g>60 && 2*b<g && r>=g; }
private bool isGem(int r,int g,int b){ return r>150 && b>150 && g<80; }

private enum Look:ubyte{ keep, red, fur, belt, buckle, skin, leather }
private static immutable int[2][4] neighbours=[[-1,0],[1,0],[0,-1],[0,1]];
private static immutable float[3] plainSkin=[226,160,22];

/// Returns painted copies of Sorcha's textures (the inputs are not changed).
SuperImage[] paintSorchaOutfit(B)(ref Saxs!B model,SuperImage[] images){
	auto result=images.dup;
	if(!isOriginalSorcha(model) || images.length!=model.bodyParts.length) return result;
	auto joints=restJoints(model);
	foreach(part;[torso,stockingLeg,head,bareLeg,rightArm,leftArm]){
		auto source=images[part];
		if(source.bitDepth!=8 || source.channels<3) continue;
		auto w=source.width, h=source.height, ch=source.channels;
		// Rest-pose position of every texel covered by the mesh.
		auto where=new Vector3f[](w*h);
		auto covered=new bool[](w*h);
		auto vertices=model.bodyParts[part].vertices;
		foreach(face;model.bodyParts[part].faces){
			Vector2f[3] uv; Vector3f[3] p;
			foreach(k;0..3){
				uv[k]=Vector2f(vertices[face[k]].uv.x*w,vertices[face[k]].uv.y*h);
				p[k]=restPosition(model,joints,vertices[face[k]]);
			}
			float det=(uv[1].y-uv[2].y)*(uv[0].x-uv[2].x)+(uv[2].x-uv[1].x)*(uv[0].y-uv[2].y);
			if(abs(det)<1e-9f) continue;
			int x0=cast(int)floor(min(uv[0].x,uv[1].x,uv[2].x))-1, x1=cast(int)floor(max(uv[0].x,uv[1].x,uv[2].x))+1;
			int y0=cast(int)floor(min(uv[0].y,uv[1].y,uv[2].y))-1, y1=cast(int)floor(max(uv[0].y,uv[1].y,uv[2].y))+1;
			foreach(ty;max(y0,0)..min(y1+1,cast(int)h)) foreach(tx;x0..x1+1){
				float cx=tx+0.5f, cy=ty+0.5f;
				float l0=((uv[1].y-uv[2].y)*(cx-uv[2].x)+(uv[2].x-uv[1].x)*(cy-uv[2].y))/det;
				float l1=((uv[2].y-uv[0].y)*(cx-uv[2].x)+(uv[0].x-uv[2].x)*(cy-uv[2].y))/det;
				float l2=1-l0-l1;
				if(l0<-0.02f || l1<-0.02f || l2<-0.02f) continue;
				auto i=ty*w+((tx%cast(int)w)+w)%w;
				where[i]=l0*p[0]+l1*p[1]+l2*p[2];
				covered[i]=true;
			}
		}
		auto pixels=source.data;
		ubyte[3] color(size_t i){ return [pixels[i*ch],pixels[i*ch+1],pixels[i*ch+2]]; }
		bool skinAt(size_t i){ auto c=color(i); return isSkin(c[0],c[1],c[2]); }
		// Skin next to the sleeves (shoulder caps), for the fur at the top of each sleeve.
		auto nearSkin=new bool[](w*h);
		if(part==rightArm || part==leftArm){
			foreach(i;0..w*h) nearSkin[i]=covered[i] && skinAt(i);
			foreach(step;0..3){
				auto next=nearSkin.dup;
				foreach(y;0..h) foreach(x;0..w) if(nearSkin[y*w+x]){
					foreach(d;neighbours){
						auto nx=(x+d[0]+w)%w, ny=cast(long)y+d[1];
						if(ny>=0 && ny<h) next[ny*w+nx]=true;
					}
				}
				nearSkin=next;
			}
		}
		// The bare leg continues the painted skin at the top of the thigh, column by column.
		auto skinColumn=new float[3][](w);
		if(part==bareLeg){
			float[3] mean=0; int meanCount;
			foreach(i;0..w*h) if(covered[i] && skinAt(i)){ auto c=color(i); foreach(k;0..3) mean[k]+=c[k]; ++meanCount; }
			if(meanCount) foreach(k;0..3) mean[k]/=meanCount; else mean=plainSkin;
			foreach(x;0..w){
				float[3] sum=0; int count;
				foreach(y;0..h){
					auto i=y*w+x;
					if(covered[i] && where[i].z>-0.203f && skinAt(i)){ auto c=color(i); foreach(k;0..3) sum[k]+=c[k]; ++count; }
				}
				foreach(k;0..3) skinColumn[x][k]=count?sum[k]/count:mean[k];
			}
		}

		float[2] strip=[2,2];
		if(part==stockingLeg || part==bareLeg || part==rightArm || part==leftArm) strip=furStrip(model,joints,part);
		Look look(size_t i){
			if(!covered[i]) return Look.keep;
			auto p=where[i]; auto c=color(i);
			float row=(i/w+0.5f)/h;
			float edge=wobble(p);
			if(part==torso){
				float dx=abs(p.x-centre);
				if(p.z>=beltTop){
					// Bodice up to under the bust at the front, higher at the sides and back.
					float side=clamp((dx-0.04f)/0.12f,0.0f,1.0f);
					float frontness=clamp((p.y+0.04f)/0.12f,0.0f,1.0f);
					float top=(0.318f+0.085f*side*side)*frontness+0.395f*(1-frontness)+0.006f*edge;
					if(abs(p.z-top)<0.017f) return Look.fur;
					if(p.z<top) return Look.red;
					if(dx>0.17f && !isSkin(c[0],c[1],c[2]) && !isGem(c[0],c[1],c[2])) return Look.red; // shoulders: sleeves
					return Look.keep;
				}
				if(p.z>=beltBottom){
					if(p.y>0 && dx<0.04f && (dx>0.026f || p.z<beltBottom+0.011f || p.z>beltTop-0.011f)) return Look.buckle;
					return Look.belt;
				}
				// Briefs narrowing to the crotch, with fur along the leg openings.
				float half=0.045f+0.75f*(p.z+0.15f);
				if(half>0){
					if(abs(dx-half)<0.022f+0.004f*edge) return Look.fur;
					if(dx<half) return Look.red;
				}
				// Fur around the tops of the thighs; below it one leg wears the stocking.
				float rim=thighRim+0.006f*edge;
				if(abs(p.z-rim)<0.02f) return Look.fur;
				if(p.z<rim && p.x>centre) return Look.red;
				return isSkin(c[0],c[1],c[2]) || isGem(c[0],c[1],c[2]) ? Look.keep : Look.skin;
			}
			if(part==stockingLeg || part==bareLeg){
				if(row<strip[0]){
					if(part==stockingLeg) return Look.red;
					return isSkin(c[0],c[1],c[2]) ? Look.keep : Look.skin;
				}
				if(row<=strip[1]) return Look.fur;
				return isGem(c[0],c[1],c[2]) ? Look.keep : Look.leather;
			}
			if(part==rightArm || part==leftArm){
				if(row>strip[1]) return Look.keep; // gloves and hands
				if(row>=strip[0]) return Look.fur;
				if(isSkin(c[0],c[1],c[2])) return Look.keep;
				if(abs(p.x)<0.34f && nearSkin[i]) return Look.fur;
				return Look.red;
			}
			if(part==head){
				// The headband under the hat becomes the hat itself, fur at the forehead.
				float bottom=p.y>0.02f ? turbanBottom : turbanBottom-0.045f; // no eyes at the back
				if(p.z<bottom || p.z>turbanTop) return Look.keep;
				bool tinted=c[2]>c[1]+12 || c[0]>c[1]+20; // purple or blue, not the black hair
				if(c[0]+c[1]+c[2]<135 && !tinted) return Look.keep;
				return Look.red;
			}
			return Look.keep;
		}

		auto painted=source.dup;
		auto out_=painted.data;
		auto done=new bool[](w*h);
		foreach(y;0..h) foreach(x;0..w){
			auto i=y*w+x;
			auto c=color(i);
			int light=max(c[0],c[1],c[2]);
			int[3] rgb;
			final switch(look(i)){
				case Look.keep: continue;
				case Look.red: rgb=[65+light*150/255,5+light*24/255,12+light*33/255]; break;
				case Look.fur:
					int shade=214+cast(int)(36*hash(cast(int)x,cast(int)y,cast(int)part));
					rgb=[shade,shade-4,shade-1]; break;
				case Look.belt: rgb=[18+light/8,12+light/12,12+light/12]; break;
				case Look.buckle:
					int glint=cast(int)(30*hash(cast(int)x,cast(int)y,5));
					rgb=[205+glint/2,145+glint,30+glint/3]; break;
				case Look.skin:
					float jitter=0.94f+0.08f*hash(cast(int)x,cast(int)y,9);
					float[3] s=part==bareLeg?skinColumn[x]:plainSkin;
					rgb=[cast(int)(s[0]*jitter),cast(int)(s[1]*jitter),cast(int)(s[2]*jitter)]; break;
				case Look.leather:
					int lum=(c[0]+c[1]+c[2])/3;
					rgb=[24+lum*36/100,19+lum*30/100,22+lum*33/100]; break;
			}
			foreach(k;0..3) out_[i*ch+k]=cast(ubyte)clamp(rgb[k],0,255);
			done[i]=true;
		}
		// Extend painted regions a little past the mesh's UV edges so that texture
		// filtering does not pull in the original colours.
		foreach(step;0..2){
			auto next=done.dup;
			foreach(y;0..h) foreach(x;0..w){
				auto i=y*w+x;
				if(done[i] || covered[i]) continue;
				foreach(d;neighbours){
					auto nx=(x+d[0]+w)%w, ny=cast(long)y+d[1];
					if(ny<0 || ny>=h) continue;
					auto j=ny*w+nx;
					if(!done[j]) continue;
					foreach(k;0..3) out_[i*ch+k]=out_[j*ch+k];
					next[i]=true;
					break;
				}
			}
			done=next;
		}
		result[part]=painted;
	}
	return result;
}

private SuperImage furImage(){
	enum size=32;
	auto fur=image(size,size,3);
	foreach(y;0..size) foreach(x;0..size){
		// Fine strands with soft variation; stays white under the game's lighting.
		float v=0.83f+0.13f*hash(x,y,21)+0.04f*sin(x*1.7f+3*hash(x/4,0,22));
		auto i=(y*size+x)*3;
		fur.data[i]=cast(ubyte)(255*v);
		fur.data[i+1]=cast(ubyte)(252*v);
		fur.data[i+2]=cast(ubyte)(254*v);
	}
	return fur;
}

private struct EdgeKey{ ulong a,b; }

/// Adds raised fur cuffs at the tops of both boots and at both sleeve ends.
/// Each cuff copies a band of the original skin a little outward along the
/// normals, with the same bones and weights, and closes its edges.
void addSorchaFur(B)(ref Saxs!B model){
	if(model.bones.length!=32 || model.bodyParts.length<9) return;
	auto joints=restJoints(model);
	BodyPart!B fur;
	int[int] outward;
	int lifted(int k){
		if(auto s=k in outward) return *s;
		auto q=model.positions[k];
		auto n=q.normal;
		if(n.length>1e-6f) n=n.normalized;
		float thickness=0.022f*(0.7f+0.6f*hash(k,7,3));
		model.positions~=Position(q.bone,q.offset+n*thickness,q.weight,q.normal);
		return outward[k]=cast(int)model.positions.length-1;
	}
	uint[ulong] inner,outer;
	uint vertexFor(size_t part,uint index,bool raised){
		auto key=(cast(ulong)part<<32)|index;
		auto table=raised?&outer:&inner;
		if(auto i=key in *table) return *i;
		auto source=model.bodyParts[part].vertices[index];
		int[3] refs; size_t count;
		foreach(k;source.indices) refs[count++]=raised?lifted(k):k;
		fur.vertices~=Vertex(refs[0..count],source.uv*6.0f);
		return (*table)[key]=cast(uint)fur.vertices.length-1;
	}
	ulong geometry(size_t part,uint index){
		ulong key=0;
		foreach(n,k;model.bodyParts[part].vertices[index].indices) key|=cast(ulong)(k+1)<<(21*n);
		return key;
	}
	void band(size_t part){
		auto faces=model.bodyParts[part].faces;
		auto vertices=model.bodyParts[part].vertices;
		auto strip=furStrip(model,joints,part);
		bool inside(ref const Vertex v){ return v.uv.y>=strip[0] && v.uv.y<=strip[1]; }
		bool[] chosen=new bool[](faces.length);
		int[EdgeKey] edges;
		EdgeKey edgeKey(uint a,uint b){
			auto x=geometry(part,a), y=geometry(part,b);
			return x<y?EdgeKey(x,y):EdgeKey(y,x);
		}
		foreach(f,face;faces){
			chosen[f]=true;
			foreach(k;0..3) chosen[f]&=inside(vertices[face[k]]);
			if(!chosen[f]) continue;
			foreach(k;0..3) ++edges[edgeKey(face[k],face[(k+1)%3])];
		}
		foreach(f,face;faces){
			if(!chosen[f]) continue;
			fur.faces~=[vertexFor(part,face[0],true),vertexFor(part,face[1],true),vertexFor(part,face[2],true)];
			// Close the open edges of the band with a short wall, facing away from it.
			Vector3f[3] p;
			foreach(k;0..3) p[k]=restPosition(model,joints,vertices[face[k]]);
			auto normal=restNormal(model,vertices[face[0]])+restNormal(model,vertices[face[1]])+restNormal(model,vertices[face[2]]);
			bool sameWay=dot(cross(p[1]-p[0],p[2]-p[0]),normal)>0;
			foreach(k;0..3){
				auto a=face[k], b=face[(k+1)%3];
				if(edges[edgeKey(a,b)]!=1) continue;
				auto ia=vertexFor(part,a,false), ib=vertexFor(part,b,false);
				auto oa=vertexFor(part,a,true), ob=vertexFor(part,b,true);
				if(sameWay){ fur.faces~=[ia,ib,ob]; fur.faces~=[ia,ob,oa]; }
				else{ fur.faces~=[ia,ob,ib]; fur.faces~=[ia,oa,ob]; }
			}
		}
	}
	foreach(limb;[stockingLeg,bareLeg,rightArm,leftArm]) band(limb);
	if(!fur.faces.length) return;
	fur.texture=B.makeTexture(furImage(),false);
	model.bodyParts~=fur;
}

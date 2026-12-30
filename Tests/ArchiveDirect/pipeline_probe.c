/* TEST-ONLY: bounded queue experiment. Production remains the simpler,
   synchronous FARReplayStream until representative evidence warrants it. */
#include "Stream/FARDirectCapture.h"
#include <assert.h>
#include <errno.h>
#include <inttypes.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>
enum{BUF=256*1024};
typedef struct{int kind,type;char path[4096];uint32_t mode;int64_t time;uint64_t size;unsigned char data[BUF];} Event;
typedef struct {
	pthread_mutex_t lock;pthread_cond_t changed;Event events[2];int head,count,abort,done;
	FARStreamPlan *plan;FARResult reader;int readerErr;
} Pipe;
static int push(Pipe *p,int kind,const char *path,int type,uint32_t mode,int64_t time,uint64_t size,const void *bytes){
	pthread_mutex_lock(&p->lock);
	while(p->count==2 && !p->abort)pthread_cond_wait(&p->changed,&p->lock);
	if(p->abort){pthread_mutex_unlock(&p->lock);return ECANCELED;}
	Event *e=&p->events[(p->head+p->count)%2];
	e->kind=kind;e->type=type;e->mode=mode;e->time=time;e->size=size;
	if(path){size_t n=strlen(path);if(n>=sizeof(e->path)){pthread_mutex_unlock(&p->lock);return ENAMETOOLONG;}memcpy(e->path,path,n+1);}
	if(bytes){if(size>sizeof(e->data)){pthread_mutex_unlock(&p->lock);return EOVERFLOW;}memcpy(e->data,bytes,(size_t)size);}
	++p->count;pthread_cond_broadcast(&p->changed);pthread_mutex_unlock(&p->lock);return 0;
}
static int entry(void *p,const char *path,int type,uint32_t mode,int64_t t,uint64_t n,const char *target){
	if(target)return ENOTSUP;
	return push(p,1,path,type,mode,t,n,NULL);
}
static int bytes(void *p,const void *data,size_t n){return push(p,2,NULL,0,0,0,n,data);}
static int end_file(void *p){return push(p,3,NULL,0,0,0,0,NULL);}
static int32_t stopped(void *ctx,uint64_t done,uint64_t total){
	(void)done;(void)total;Pipe *p=ctx;pthread_mutex_lock(&p->lock);int stop=p->abort;pthread_mutex_unlock(&p->lock);return stop;
}
static void *produce(void *arg){
	Pipe *p=arg;FSSnapshotSink sink={entry,bytes,end_file};int error=0;
	FARResult r=FARReplayStream(p->plan,BUF,&sink,p,stopped,p,&error);
	pthread_mutex_lock(&p->lock);p->reader=r;p->readerErr=error;p->done=1;
	pthread_cond_broadcast(&p->changed);pthread_mutex_unlock(&p->lock);return NULL;
}
static int consume(Pipe *p,FSSnapshotImport *tx,uint64_t faultAfter){
	pthread_t worker;int err=pthread_create(&worker,NULL,produce,p);if(err)return err;
	uint64_t readBytes=0;const FSSnapshotSink *sink=fs_snapshot_import_sink();
	for(;;){
		pthread_mutex_lock(&p->lock);
		while(!p->count&&!p->done)pthread_cond_wait(&p->changed,&p->lock);
		if(!p->count&&p->done){pthread_mutex_unlock(&p->lock);break;}
		Event *e=&p->events[p->head];pthread_mutex_unlock(&p->lock);
		switch(e->kind){
			case 1:err=sink->entry(tx,e->path,e->type,e->mode,e->time,e->size,NULL);break;
			case 2:readBytes+=e->size;err=(faultAfter&&readBytes>=faultAfter)?ECANCELED:sink->bytes(tx,e->data,(size_t)e->size);break;
			case 3:err=sink->end_file(tx);break;default:err=EINVAL;
		}
		pthread_mutex_lock(&p->lock);
		p->head=(p->head+1)%2;--p->count;if(err)p->abort=1;
		pthread_cond_broadcast(&p->changed);pthread_mutex_unlock(&p->lock);if(err)break;
	}
	pthread_join(worker,NULL);
	return err?err:p->readerErr?p->readerErr:p->reader==FAR_OK?0:EBADMSG;
}
static double seconds(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return (double)t.tv_sec+t.tv_nsec/1e9;}
int main(int argc,char **argv){
	if(argc!=5)return 2;
	int concurrent=atoi(argv[1]); const char *src=argv[2],*store=argv[3],*id=argv[4];
	FAIFile *f=FAIOpen(src);if(!f)return 3;FARStreamPlan *plan=NULL;FARStreamPlanInfo info={0};
	double start=seconds();int rc=FARPrepareStream(FAIDescriptor(f),32u<<20,NULL,NULL,&plan,&info);
	if(rc)return 4;
	FSSnapshotImport *tx=NULL;FSSnapshotStats stats={0};
	rc=fs_snapshot_import_begin(store,id,info.regular_bytes,info.entry_count,0,NULL,NULL,NULL,&tx);if(rc)return 5;
	uint64_t cancel=getenv("FAR_PIPE_CANCEL")?strtoull(getenv("FAR_PIPE_CANCEL"),NULL,10):0;
	if(concurrent){
		Pipe *p=calloc(1,sizeof(*p));assert(p);p->plan=plan;pthread_mutex_init(&p->lock,NULL);pthread_cond_init(&p->changed,NULL);
		rc=consume(p,tx,cancel);pthread_mutex_destroy(&p->lock);pthread_cond_destroy(&p->changed);free(p);
	}else{int sinkError=0;rc=FARReplayStream(plan,BUF,fs_snapshot_import_sink(),tx,NULL,NULL,&sinkError);if(!rc)rc=sinkError;}
	if(!rc&&!FAIUnchanged(f))rc=EIO;
	if(rc)fs_snapshot_import_abort(&tx);else rc=fs_snapshot_import_commit(&tx,&stats);
	double elapsed=seconds()-start;
	struct rusage ru;getrusage(RUSAGE_SELF,&ru);int64_t rss=ru.ru_maxrss;
#ifdef __APPLE__
	rss/=1024;
#else
	FILE *s=fopen("/proc/self/status","r");if(s){char line[200];while(fgets(line,sizeof(line),s))if(sscanf(line,"VmHWM: %" SCNd64 " kB",&rss)==1)break;fclose(s);}
#endif
	double cpu=ru.ru_utime.tv_sec+ru.ru_stime.tv_sec+(ru.ru_utime.tv_usec+ru.ru_stime.tv_usec)/1e6;
	int check=0;if(!rc){FSSnapshotStats v={0};check=fs_snapshot(FS_VALIDATE,store,id,NULL,NULL,NULL,NULL,&v);
		if(!check && strcmp(v.manifest_sha256,stats.manifest_sha256))check=EBADMSG;
	}else{FSSnapshotStats v={0};if(fs_snapshot(FS_EXISTS,store,id,NULL,NULL,NULL,NULL,&v)==0)return 6;}
	printf("{\"pipeline\":%d,\"error\":%d,\"validation\":%d,\"bytes\":%" PRIu64 ",\"seconds\":%.6f,\"cpu_seconds\":%.6f,\"rss_kib\":%" PRId64 ",\"queue_struct_bytes\":%zu}\n",
		   concurrent,rc,check,stats.logical_bytes,elapsed,cpu,rss,concurrent?sizeof(Pipe):0);
	FARFreeStream(plan);FAIClose(f);return check?7:0;
}

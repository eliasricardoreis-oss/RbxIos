int kl_app_configure(const char *resources, const char *container);
const char *kl_app_status(void);
#include <stdint.h>
void kl_ovrp_set_head_pose(float px, float py, float pz, float qx, float qy, float qz, float qw);
void kl_ovrp_set_hand_motion(int hand, float px, float py, float pz, float qx, float qy, float qz, float qw,
                             float vx, float vy, float vz, float avx, float avy, float avz);
void kl_ovrp_set_controller_input(int hand, uint32_t buttons, uint32_t touches,
                                  float index_trigger, float hand_trigger, float stick_x, float stick_y);
int kl_app_boot(void);
void kl_ovrp_set_eye_offset(int eye, float x, float y, float z);
void kl_ovrp_set_display_frequency(float hz);
int kl_app_guest_start(void);
void kl_app_guest_publish(void);
int kl_app_guest_state(void);
int kl_ovrp_last_complete_stage(void);
void *kl_glfb_eye_mtl_texture(int eye, int stage, int *out_slice);
int kl_glfb_eye_mtl_origin_top_left(int eye, int stage);
typedef struct { void *texture; int slice; int w, h; } kl_mtl_eye_texture;
typedef int (*kl_glfb_mtl_provider)(int eye, int stage, int w, int h, uint32_t internal_fmt,
                                    kl_mtl_eye_texture *out, void *ctx);
void kl_glfb_set_mtl_provider(kl_glfb_mtl_provider fn, void *ctx);
void *kl_glfb_mtl_device(void);
uint64_t app_stage_tag(int stage);
int kl_ovrp_haptics_pull(int hand, float *amplitude, float *seconds);
void kl_ovrp_set_battery_level(int level);
void kl_ovrp_set_battery_charging(int charging);
void kl_ovrp_set_head_pose_tag(uint64_t tag);
void kl_glfb_set_gpu_fence(void *mtl_shared_event);
uint64_t kl_glfb_gpu_fence_value(void);
int kl_openxr_passthrough_active(void);

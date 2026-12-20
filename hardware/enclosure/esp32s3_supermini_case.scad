// Invisible Hand — ESP32-S3 Super Mini Parametric Enclosure v4 (Ruler-Verified, mm)
// Measured directly off user's steel-ruler photo (22.00 px/mm):
//   PCB: 23.00 x 18.00 x 1.60 mm (9 pins/side)
//   BOOT: u=4.20, v=8.40 mm | RESET: u=13.05, v=8.40 mm | RGB LED 48: u=14.20, v=17.70 mm

$fn = 32;
part = "set"; // "set" | "base" | "lid"

wall    = 1.60;
floor_t = 1.40;
roof_t  = 1.40;

pcb_w   = 18.00;
pcb_l   = 23.00;
clr_x   = 0.30;
clr_y   = 0.30;

cav_w   = pcb_w + 2 * clr_x; // 18.60 mm
cav_l   = pcb_l + 2 * clr_y; // 23.60 mm
rail_h  = 1.00;
rail_w  = 1.50;
cav_h   = 6.20;

out_w   = cav_w + 2 * wall;  // 21.80 mm
out_l   = cav_l + 2 * wall;  // 26.80 mm
base_h  = floor_t + cav_h;   // 7.60 mm (total height with roof = 9.00 mm)

pcb_x0  = wall + clr_x;      // 1.90 mm
pcb_y0  = wall;              // 1.60 mm

usbc_w  = 11.60;
usbc_z0 = floor_t + rail_h + 0.60;

lip_tol = 0.25;
lip_thk = 1.20;
lip_h   = 1.80;

btn_w   = 3.20;
btn_l   = 4.20;
btn_y0  = pcb_y0 + 8.40 - btn_l / 2;
boot_x0 = pcb_x0 + 4.20 - btn_w / 2;
rst_x0  = pcb_x0 + 13.05 - btn_w / 2;

led_s      = 2.60;
rgb_led_x0 = pcb_x0 + 14.20 - led_s / 2;
rgb_led_y0 = pcb_y0 + 17.70 - led_s / 2;

module rounded_box(w, l, h, r=1.0) {
    hull() {
        for (x = [r, w - r])
            for (y = [r, l - r])
                translate([x, y, 0]) cylinder(r=r, h=h);
    }
}

module base_shell() {
    difference() {
        rounded_box(out_w, out_l, base_h, 1.0);
        translate([wall, wall, floor_t])
            cube([cav_w, cav_l, cav_h + 1]);
        translate([(out_w - usbc_w)/2, -1, usbc_z0])
            cube([usbc_w, wall + 2, base_h - usbc_z0 + 1]);
    }
    translate([wall, wall, floor_t]) cube([rail_w, cav_l, rail_h]);
    translate([out_w - wall - rail_w, wall, floor_t]) cube([rail_w, cav_l, rail_h]);
}

module top_lid() {
    difference() {
        union() {
            rounded_box(out_w, out_l, roof_t, 1.0);
            translate([wall + lip_tol, wall + lip_tol, roof_t])
                difference() {
                    cube([cav_w - 2*lip_tol, cav_l - 2*lip_tol, lip_h]);
                    translate([lip_thk, lip_thk, -0.5])
                        cube([cav_w - 2*(lip_tol + lip_thk), cav_l - 2*(lip_tol + lip_thk), lip_h + 1]);
                    translate([(cav_w - 2*lip_tol - usbc_w - 0.8)/2, -1, -0.5])
                        cube([usbc_w + 0.8, lip_thk + 2, lip_h + 1]);
                }
        }
        translate([out_w - (boot_x0 + btn_w), btn_y0, -1]) cube([btn_w, btn_l, roof_t + 2]);
        translate([out_w - (rst_x0 + btn_w),  btn_y0, -1]) cube([btn_w, btn_l, roof_t + 2]);
        translate([out_w - (rgb_led_x0 + led_s), rgb_led_y0, -1]) cube([led_s, led_s, roof_t + 2]);
    }
}

if (part == "base") {
    base_shell();
} else if (part == "lid") {
    top_lid();
} else {
    base_shell();
    translate([out_w + 4, 0, 0]) top_lid();
}

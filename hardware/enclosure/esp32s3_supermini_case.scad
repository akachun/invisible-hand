// Invisible Hand — ESP32-S3 Super Mini Parametric Snap-Fit Enclosure v2 (mm)
// Matched directly to 22.52 x 18.00 mm Super Mini PCB with BOOT & RST side-by-side BEHIND USB-C!

$fn = 32;

// Render mode: "set" | "base" | "lid"
part = "set";

wall    = 1.60;
floor_t = 1.40;
roof_t  = 1.40;

pcb_w   = 18.00;
pcb_l   = 22.52;
clr_x   = 0.30;
clr_y   = 0.34;

cav_w   = pcb_w + 2 * clr_x; // 18.60 mm
cav_l   = pcb_l + 2 * clr_y; // 23.20 mm
rail_h  = 1.00;              // Clears underside USB-C shield legs
rail_w  = 1.60;
cav_h   = 6.80;

out_w   = cav_w + 2 * wall;  // 21.80 mm
out_l   = cav_l + 2 * wall;  // 26.40 mm
base_h  = floor_t + cav_h;   // 8.20 mm

pcb_x0  = wall + clr_x;      // 1.90 mm
pcb_y0  = wall;              // 1.60 mm (USB-C overhangs flush with front face)

usbc_w  = 11.60;
usbc_z0 = floor_t + rail_h + 0.60;

lip_tol = 0.25;
lip_thk = 1.20;
lip_h   = 1.80;

// Exact BOOT & RST buttons: side-by-side behind USB-C (Y_pcb = 8.4mm, X_pcb = 6.5 & 11.5mm)
btn_w   = 2.80;
btn_l   = 3.80;
btn_y0  = pcb_y0 + 8.40 - btn_l / 2;
boot_x0 = pcb_x0 + 6.50 - btn_w / 2;
rst_x0  = pcb_x0 + 11.50 - btn_w / 2;

// Exact Power & Status LEDs
led_s      = 2.20;
pwr_led_x0 = pcb_x0 + 3.50 - led_s / 2;
pwr_led_y0 = pcb_y0 + 5.50 - led_s / 2;
st_led_x0  = pcb_x0 + 13.20 - led_s / 2;
st_led_y0  = pcb_y0 + 11.20 - led_s / 2;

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
    // Printed upside-down (mirrored in X so flipping 180° around Y aligns every hole onto PCB!)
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
        // Mirrored BOOT & RST slots
        translate([out_w - (boot_x0 + btn_w), btn_y0, -1]) cube([btn_w, btn_l, roof_t + 2]);
        translate([out_w - (rst_x0 + btn_w),  btn_y0, -1]) cube([btn_w, btn_l, roof_t + 2]);
        // Mirrored Power & Status LED holes
        translate([out_w - (pwr_led_x0 + led_s), pwr_led_y0, -1]) cube([led_s, led_s, roof_t + 2]);
        translate([out_w - (st_led_x0 + led_s),  st_led_y0,  -1]) cube([led_s, led_s, roof_t + 2]);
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

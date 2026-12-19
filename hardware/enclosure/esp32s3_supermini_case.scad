// Invisible Hand — ESP32-S3 Super Mini Parametric Snap-Fit Enclosure (mm)
// All parameters editable in OpenSCAD if you need tighter/looser fit for another board batch.

$fn = 32;

// Render mode: "set" | "base" | "lid"
part = "set";

wall    = 1.60;
floor_t = 1.40;
roof_t  = 1.40;

cav_w   = 18.60; // 18.0 mm PCB + 0.6 mm clearance
cav_l   = 23.20; // 22.52 mm PCB + 0.68 mm clearance
rail_h  = 1.00;  // Underside pad clearance rails
rail_w  = 1.60;
cav_h   = 6.80;

out_w   = cav_w + 2 * wall; // 21.80 mm
out_l   = cav_l + 2 * wall; // 26.40 mm
base_h  = floor_t + cav_h;  // 8.20 mm

usbc_w  = 11.60;
usbc_z0 = floor_t + rail_h + 0.60;

lip_tol = 0.25;  // Friction-fit tolerance (0.20 tighter / 0.30 looser)
lip_thk = 1.20;
lip_h   = 1.80;

slot_w  = 3.20;
slot_l  = 4.60;
slot_y  = wall + 2.60;
led_s   = 2.40;
led_y   = wall + 12.20;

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
        // Main PCB cavity
        translate([wall, wall, floor_t])
            cube([cav_w, cav_l, cav_h + 1]);
        // Support-free front USB-C cutout
        translate([(out_w - usbc_w)/2, -1, usbc_z0])
            cube([usbc_w, wall + 2, base_h - usbc_z0 + 1]);
    }
    // Left & right underside PCB support rails
    translate([wall, wall, floor_t]) cube([rail_w, cav_l, rail_h]);
    translate([out_w - wall - rail_w, wall, floor_t]) cube([rail_w, cav_l, rail_h]);
}

module top_lid() {
    // Oriented upside-down (roof on Z=0) for 100% support-free printing
    difference() {
        union() {
            rounded_box(out_w, out_l, roof_t, 1.0);
            // Inner friction-fit lip
            translate([wall + lip_tol, wall + lip_tol, roof_t])
                difference() {
                    cube([cav_w - 2*lip_tol, cav_l - 2*lip_tol, lip_h]);
                    translate([lip_thk, lip_thk, -0.5])
                        cube([cav_w - 2*(lip_tol + lip_thk), cav_l - 2*(lip_tol + lip_thk), lip_h + 1]);
                    // Clear USB-C receptacle on front wall
                    translate([(cav_w - 2*lip_tol - usbc_w - 0.8)/2, -1, -0.5])
                        cube([usbc_w + 0.8, lip_thk + 2, lip_h + 1]);
                }
        }
        // BOOT & RST elongated slots
        translate([wall + 1.6, slot_y, -1]) cube([slot_w, slot_l, roof_t + 2]);
        translate([out_w - wall - 1.6 - slot_w, slot_y, -1]) cube([slot_w, slot_l, roof_t + 2]);
        // Status LED viewport
        translate([(out_w - led_s)/2, led_y, -1]) cube([led_s, led_s, roof_t + 2]);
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

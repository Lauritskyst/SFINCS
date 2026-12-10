module sfincs_openacc
   !
   ! Headers auto-generated, ask main developers in case of doubts
   !
   ! OpenMP target (GPU) memory management: copies the model arrays to the device and
   ! removes them again. The arrays are mapped with map(to:) at initialisation and
   ! referenced as map(tofrom:) in the target regions in the other modules, which
   ! behaves as present on the device without copying back and forth per region.
   !
   ! Porting notes OpenACC -> OpenMP target (the OpenACC version used !$acc
   ! directives plus stacked CPU !$omp parallel/do on the same loops, and ran on
   ! NVIDIA GPUs; this version uses OpenMP only and runs on AMD GPUs with amdflang):
   !
   ! - !$acc parallel / parallel loop / kernels present(...) + !$acc loop gang
   !   vector  ->  !$omp target teams distribute parallel do map(tofrom: ...)
   ! - the stacked CPU !$omp parallel / !$omp do directives were removed from those
   !   loops: with one OpenMP compilation they would execute the loop again on the
   !   host after the target region. Their schedule(dynamic,256) clauses were a CPU
   !   optimisation and are meaningless on a GPU. Host-only loops keep their CPU
   !   OpenMP.
   ! - map(tofrom:) is used instead of OpenACC present(...): amdflang-24 fatally
   !   rejects present for unallocated arrays (arrays of inactive processes are
   !   legitimately unallocated), while tofrom on an already-mapped array behaves
   !   as present without per-region copying, and tolerates unallocated arrays.
   ! - !$acc enter data copyin(...) / exit data delete(...)
   !    ->  !$omp target enter data map(to:) / !$omp target exit data map(delete:)
   ! - !$acc update host/device(x)  ->  !$omp target update from/to(x)
   ! - the single !$acc routine seq (evaluate_rule, sfincs_rule_expression.f90)
   !    ->  !$omp declare target
   ! - two OpenACC constructs had no working OpenMP equivalent under amdflang-24
   !   and were restructured: the array reduction in sfincs_urban_drainage.f90
   !   (replaced by omp atomic updates) and the move_alloc rotation of q/q0 and
   !   uv/uv0 in sfincs_momentum.f90 (replaced by a device-side copy; a rotated
   !   host allocatable detaches from its device mapping and corrupts
   !   omp target update).
   !
   ! do concurrent variant (this branch): on top of the OpenMP-target port,
   ! the compute loops were changed again from
   ! !$omp target teams distribute parallel do to plain Fortran 2018
   ! do concurrent loops, lowered to device loops by amdflang-24's
   ! -fdo-concurrent=device flag:
   !
   ! - the OpenMP private(...) lists became do concurrent local(...) (minus
   !   the loop variable; nested loop indices are added), reduction clauses
   !   became reduce(op : var). No OpenMP directive is attached to the loop.
   ! - the map clause is dropped: the implicitly generated device regions
   !   behave as present for the arrays mapped here with map(to:), without
   !   per-loop copying (verified).
   ! - the data directives above (target enter data / exit data) and all
   !   !$omp target update from/to(...) directives stay unchanged.
   ! - the regions that use !$omp atomic on array elements (in
   !   sfincs_discharges.f90, sfincs_src_structures.f90 and two in
   !   sfincs_urban_drainage.f90) keep the OpenMP target construct: OpenMP
   !   directives are not allowed inside a do concurrent construct.
   ! - known flang-24 limitations found on the way (see
   !   build_scripts/do_concurrent_gpu_notes.md): array(-element) reduce is
   !   not supported on the GPU; procedures called in a do concurrent must be
   !   pure; and flang crashes when a variable is local() in a do concurrent
   !   and private() in a host !$omp parallel in the same routine (the CPU
   !   kcs=2 boundary loop therefore lives in its own routine,
   !   update_kcs2_boundary_points in sfincs_boundaries.f90).
   !
   !
   ! Subroutines / functions:
   !
   !   initialize_openacc()
   !     Copy the model arrays to GPU memory.
   !     Called from: sfincs_initialize (sfincs_lib)
   !
   !   finalize_openacc()
   !     Delete the model arrays from GPU memory.
   !     Called from: sfincs_finalize (sfincs_lib)
   !
   ! ------------ Copyright notice SFINCS ------------
   !
   ! Copyright (C)  Stichting Deltares, 2016-2026.
   !
   ! This file is part of SFINCS.
   !
   ! SFINCS is free software: you can redistribute it and/or modify
   ! it under the terms of the GNU General Public License as
   ! published by the Free Software Foundation version 3.
   !
   ! SFINCS is distributed in the hope that it will be useful,
   ! but WITHOUT ANY WARRANTY; without even the implied warranty of
   ! MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
   ! GNU General Public License for more details.
   !
   ! You should have received a copy of the GNU General Public License
   ! along with SFINCS.  If not, see <http://www.gnu.org/licenses/>.
   !
   ! contact: software@deltares.nl
   ! Stichting Deltares
   ! P.O. Box 177
   ! 2600 MH Delft, The Netherlands
   !
   ! All indications, logos of, and references to, "SFINCS"
   ! remain the property of Stichting Deltares. All rights reserved.
   !
   ! ------------ Copyright notice SFINCS ------------
   !
   use sfincs_data
   use sfincs_src_structures
   use sfincs_discharges,      only: qtsrc, nmindsrc
   use sfincs_rule_expression, only: rule_opcode, rule_atom, rule_cmp, rule_threshold, &
                                     rule_start, rule_length
   use sfincs_urban_drainage,  only: urban_drainage_zone_indices, urban_drainage_outfall_index, &
                                     urban_drainage_qmax, urban_drainage_backflow_coef, &
                                     urban_drainage_q_total, urban_drainage_cumulative_volume, &
                                     urb_zone_type_id, urb_zone_injection_rate, urb_zone_maximum_capacity, &
                                     urb_zone_cumulative_injection, &
                                     urb_zone_h_threshold, urb_zone_check_valve, urb_zone_include_outfall, &
                                     urb_zone_dh_design_min
   !
   implicit none
   !
contains
   !
   subroutine initialize_openacc()
   !
   ! Copy the model arrays to GPU memory.
   !
   ! Called from: sfincs_initialize (sfincs_lib)
   !
   !call acc_init( acc_device_nvidia )
   !
   ! Copy arrays to GPU memory
   ! 
   !$omp target enter data map(to: kcs, kfuv, kcuv, zs, zs0, zsderv, z_wetfrac, q, q0, uv, uv0, zb, zbuv, zbuvmx, zsmax, zvolmax, maxzsm, qmax, vmax, twet, t_zsmax, zsm, z_volume, &
   !$omp&          z_flags_iref, uv_flags_iref, uv_flags_type, uv_flags_dir, mask_adv, &
   !$omp&          index_kcuv2, nmikcuv2, nmbkcuv2, ibkcuv2, zsb, zsb0, ibuvdir, uvmean, &
   !$omp&          subgrid_uv_zmin, subgrid_uv_zmax, subgrid_uv_havg, subgrid_uv_nrep, subgrid_uv_pwet, &
   !$omp&          subgrid_uv_havg_zmax, subgrid_uv_nrep_zmax, subgrid_uv_fnfit, subgrid_uv_navg_w, &
   !$omp&          subgrid_z_zmin,  subgrid_z_zmax, subgrid_z_dep, subgrid_z_volmax, &
   !$omp&          z_index_uv_md, z_index_uv_nd, z_index_uv_mu, z_index_uv_nu, &
   !$omp&          uv_index_z_nm, uv_index_z_nmu, uv_index_u_nmd, uv_index_u_nmu, uv_index_u_ndm, uv_index_u_num, &
   !$omp&          uv_index_v_ndm, uv_index_v_ndmu, uv_index_v_nm, uv_index_v_nmu, &
   !$omp&          qsrc, qtsrc, qsrc_ts, src_struc_q_now, nmindsrc, src_struc_nm_s1, src_struc_nm_s2, src_struc_type, &
   !$omp&          src_struc_direction, src_struc_shape, &
   !$omp&          src_struc_nm_o1, src_struc_nm_o2, &
   !$omp&          src_struc_q, src_struc_flow_coef, &
   !$omp&          src_struc_width, src_struc_sill_elevation, src_struc_mannings_n, &
   !$omp&          src_struc_opening_duration, src_struc_closing_duration, &
   !$omp&          src_struc_height, &
   !$omp&          src_struc_invert_1, src_struc_invert_2, &
   !$omp&          src_struc_length, &
   !$omp&          src_struc_submergence_ratio, &
   !$omp&          src_struc_z_crest, src_struc_t_breach, src_struc_z_min, &
   !$omp&          src_struc_B0, src_struc_t0, src_struc_dike_core, &
   !$omp&          src_struc_breach_width, src_struc_breach_level, &
   !$omp&          src_struc_distance, src_struc_fraction_open, &
   !$omp&          src_struc_rule_start, src_struc_rule_count, rule_list_op, rule_list_id, &
   !$omp&          rule_opcode, rule_atom, rule_cmp, rule_threshold, rule_start, rule_length, &
   !$omp&          z_index_wavemaker, wavemaker_uvmean, wavemaker_nmd, wavemaker_nmu, wavemaker_ndm, wavemaker_num, &
   !$omp&          wavemaker_index_uv, wavemaker_index_nmi, wavemaker_index_nmb, wavemaker_index_type, &
   !$omp&          wavemaker_idir, wavemaker_angfac, wavemaker_uvtrend, &
   !$omp&          wavemaker_index_wmfp1, wavemaker_index_wmfp2, wavemaker_fac_wmfp, &
   !$omp&          wavemaker_forcing_hm0_ig_t, wavemaker_forcing_tp_ig_t, wavemaker_forcing_setup_t, &
   !$omp&          structure_uv_index, structure_parameters, structure_type, structure_length, &
   !$omp&          fwuv, hm0, hm0_ig, &
   !$omp&          tauwu, tauwv, tauwu0, tauwv0, tauwu1, tauwv1, &
   !$omp&          windu, windv, windu0, windv0, windu1, windv1, windmax, &
   !$omp&          patm, patm0, patm1, patmb, nmindbnd, &
   !$omp&          nmi_gbp, index_bdr_gbp, index_zsi_bdr, dzs_bdr, &
   !$omp&          prcp, prcp0, prcp1, cumprcp, netprcp, qext, &
   !$omp&          dxminv, dxrinv, dyrinv, dxm2inv, dxr2inv, dyr2inv, dxrinvc, dyrinvc, dxm, dxrm, dyrm, cell_area_m2, cell_area, &
   !$omp&          gn2uv, fcorio2d, storage_volume, nuvisc, &
   !$omp&          cuv_index_uv, cuv_index_uv1, cuv_index_uv2, &
   !$omp&          gnapp2, &
   !$omp&          timestep_analysis_required_timestep, timestep_analysis_average_required_timestep, timestep_analysis_times_wet, timestep_analysis_times_limiting, &
   !$omp&          qinffield, qinfmap, cuminf, scs_rain, scs_Se, scs_P1, scs_F1, scs_S1, rain_T1, &
   !$omp&          ksfield, GA_head, GA_sigma, GA_sigma_max, GA_F, GA_Lu, inf_kr, horton_kd, horton_fc, horton_f0, &
   !$omp&          bucket_volume, bucket_capacity, bucket_k, bucket_drain_rate, bucket_loss, bucket_runoff, &
   !$omp&          urban_drainage_zone_indices, urban_drainage_outfall_index, urban_drainage_qmax, urban_drainage_backflow_coef, &
   !$omp&          urban_drainage_q_total, urban_drainage_cumulative_volume, &
   !$omp&          urb_zone_type_id, urb_zone_injection_rate, urb_zone_maximum_capacity, &
   !$omp&          urb_zone_cumulative_injection, &
   !$omp&          urb_zone_h_threshold, urb_zone_check_valve, urb_zone_include_outfall, urb_zone_dh_design_min )
   !
   end subroutine
   !
   subroutine finalize_openacc()
   !
   ! Delete the model arrays from GPU memory.
   !
   ! Called from: sfincs_finalize (sfincs_lib)
   !
   !$omp target exit data map(delete: kcs, kfuv, kcuv, zs, zs0, zsderv, z_wetfrac, q, q0, uv, uv0, zb, zbuv, zbuvmx, zsmax, zvolmax, maxzsm, qmax, vmax, twet, t_zsmax, zsm, z_volume, &
   !$omp&          z_flags_iref, uv_flags_iref, uv_flags_type, uv_flags_dir, mask_adv, &
   !$omp&          index_kcuv2, nmikcuv2, nmbkcuv2, ibkcuv2, zsb, zsb0, ibuvdir, uvmean, &
   !$omp&          subgrid_uv_zmin, subgrid_uv_zmax, subgrid_uv_havg, subgrid_uv_nrep, subgrid_uv_pwet, &
   !$omp&          subgrid_uv_havg_zmax, subgrid_uv_nrep_zmax, subgrid_uv_fnfit, subgrid_uv_navg_w, &
   !$omp&          subgrid_z_zmin,  subgrid_z_zmax, subgrid_z_dep, subgrid_z_volmax, &
   !$omp&          z_index_uv_md, z_index_uv_nd, z_index_uv_mu, z_index_uv_nu, &
   !$omp&          uv_index_z_nm, uv_index_z_nmu, uv_index_u_nmd, uv_index_u_nmu, uv_index_u_ndm, uv_index_u_num, &
   !$omp&          uv_index_v_ndm, uv_index_v_ndmu, uv_index_v_nm, uv_index_v_nmu, &
   !$omp&          qsrc, qtsrc, qsrc_ts, src_struc_q_now, nmindsrc, src_struc_nm_s1, src_struc_nm_s2, src_struc_type, &
   !$omp&          src_struc_direction, src_struc_shape, &
   !$omp&          src_struc_nm_o1, src_struc_nm_o2, &
   !$omp&          src_struc_q, src_struc_flow_coef, &
   !$omp&          src_struc_width, src_struc_sill_elevation, src_struc_mannings_n, &
   !$omp&          src_struc_opening_duration, src_struc_closing_duration, &
   !$omp&          src_struc_height, &
   !$omp&          src_struc_invert_1, src_struc_invert_2, &
   !$omp&          src_struc_length, &
   !$omp&          src_struc_submergence_ratio, &
   !$omp&          src_struc_z_crest, src_struc_t_breach, src_struc_z_min, &
   !$omp&          src_struc_B0, src_struc_t0, src_struc_dike_core, &
   !$omp&          src_struc_breach_width, src_struc_breach_level, &
   !$omp&          src_struc_distance, src_struc_fraction_open, &
   !$omp&          src_struc_rule_start, src_struc_rule_count, rule_list_op, rule_list_id, &
   !$omp&          rule_opcode, rule_atom, rule_cmp, rule_threshold, rule_start, rule_length, &
   !$omp&          z_index_wavemaker, wavemaker_uvmean, wavemaker_nmd, wavemaker_nmu, wavemaker_ndm, wavemaker_num, &
   !$omp&          wavemaker_index_uv, wavemaker_index_nmi, wavemaker_index_nmb, wavemaker_index_type, &
   !$omp&          wavemaker_idir, wavemaker_angfac, wavemaker_uvtrend, &
   !$omp&          wavemaker_index_wmfp1, wavemaker_index_wmfp2, wavemaker_fac_wmfp, &
   !$omp&          wavemaker_forcing_hm0_ig_t, wavemaker_forcing_tp_ig_t, wavemaker_forcing_setup_t, &
   !$omp&          structure_uv_index, structure_parameters, structure_type, structure_length, &
   !$omp&          fwuv, hm0, hm0_ig, &
   !$omp&          tauwu, tauwv, tauwu0, tauwv0, tauwu1, tauwv1, &
   !$omp&          windu, windv, windu0, windv0, windu1, windv1, windmax, &
   !$omp&          patm, patm0, patm1, patmb, nmindbnd, &
   !$omp&          nmi_gbp, index_bdr_gbp, index_zsi_bdr, dzs_bdr, &
   !$omp&          prcp, prcp0, prcp1, cumprcp, netprcp, qext, &
   !$omp&          dxminv, dxrinv, dyrinv, dxm2inv, dxr2inv, dyr2inv, dxrinvc, dyrinvc, dxm, dxrm, dyrm, cell_area_m2, cell_area, &
   !$omp&          gn2uv, fcorio2d, storage_volume, nuvisc, &
   !$omp&          cuv_index_uv, cuv_index_uv1, cuv_index_uv2, &
   !$omp&          gnapp2, &
   !$omp&          timestep_analysis_required_timestep, timestep_analysis_average_required_timestep, timestep_analysis_times_wet, timestep_analysis_times_limiting, &   
   !$omp&          qinffield, qinfmap, cuminf, scs_rain, scs_Se, scs_P1, scs_F1, scs_S1, rain_T1, &
   !$omp&          ksfield, GA_head, GA_sigma, GA_sigma_max, GA_F, GA_Lu, inf_kr, horton_kd, horton_fc, horton_f0, &
   !$omp&          bucket_volume, bucket_capacity, bucket_k, bucket_drain_rate, bucket_loss, bucket_runoff, &
   !$omp&          urban_drainage_zone_indices, urban_drainage_outfall_index, urban_drainage_qmax, urban_drainage_backflow_coef, &
   !$omp&          urban_drainage_q_total, urban_drainage_cumulative_volume, &
   !$omp&          urb_zone_type_id, urb_zone_injection_rate, urb_zone_maximum_capacity, &
   !$omp&          urb_zone_cumulative_injection, &
   !$omp&          urb_zone_h_threshold, urb_zone_check_valve, urb_zone_include_outfall, urb_zone_dh_design_min )
   !
   end
   !
end module

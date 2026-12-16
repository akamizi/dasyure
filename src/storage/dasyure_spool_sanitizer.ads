with Dasyure_Spool_IO.V2;

package Dasyure_Spool_Sanitizer is
   type Sanitizer_Result is
     (No_Sanitization_Job,
      Canonical_Ready,
      Canonical_Scheduled,
      Invalid_Quarantined,
      Poison_Quarantined,
      Sanitizer_IO_Failure);

   --  Sanitize one already-claimed acquired control.  The operation performs
   --  no network or business effect.  Every successful result leaves the
   --  control durably in ready, scheduled, or quarantine.
   procedure Sanitize
     (Partition : in out Dasyure_Spool_IO.V2.Partition_Handle;
      Job       : in out Dasyure_Spool_IO.V2.Physical_Job;
      Now_Us    : Dasyure_Spool_IO.V2.V2_Timestamp;
      Result    : out Sanitizer_Result);
end Dasyure_Spool_Sanitizer;

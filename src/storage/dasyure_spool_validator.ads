with Dasyure_Server_Config;
with Dasyure_Spool_IO.V2;

--  The validation stage of untrusted S2S input: every sender-side check
--  Dasyure applies (manual instance block, automatic block with its
--  readmission proof and re-probe, opaque-instance signals) runs here, once,
--  off the HTTP path and before dispatch.  The verdict and the facts it
--  rests on are written into the control (data.validation); a control that
--  passes moves to ready, one that fails to quarantine.  A future
--  check (an antivirus, a geo policy) is one more entry in the list.
package Dasyure_Spool_Validator is
   type Validator_Result is
     (No_Validation_Job,
      Validation_Passed,
      Validation_Rejected,
      Validator_IO_Failure);

   procedure Validate
     (Config    : Dasyure_Server_Config.Server_Config;
      Partition : in out Dasyure_Spool_IO.V2.Partition_Handle;
      Job       : in out Dasyure_Spool_IO.V2.Physical_Job;
      Now_Us    : Dasyure_Spool_IO.V2.V2_Timestamp;
      Result    : out Validator_Result);
end Dasyure_Spool_Validator;

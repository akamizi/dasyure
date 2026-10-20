with Interfaces.C;
with System;
with JSON_Limits;

package body Native_JSON is
   package C renames Interfaces.C;
   use type C.size_t;
   function Normalize_C
     (Input : System.Address; Length : C.size_t;
      Output : System.Address; Capacity, Budget : C.size_t;
      Last : out C.size_t) return C.int
     with Import, Convention => C, External_Name => "xeno_json_normalize";

   procedure Normalize
     (Input : String; Output : out String; Last : out Natural;
      Status : out Result; Budget : Allocation_Budget := 8_388_608)
   is
      Count : C.size_t := 0;
      Code : C.int;
   begin
      --  The buffer is not pre-filled: callers read Output (1 .. Last) only, and
      --  zeroing megabytes per call was half of the process's CPU time.
      
      Last := 0;
      case JSON_Limits.Check (Input) is
         when JSON_Limits.Input_Too_Large => Status := Input_Limit; return;
         when JSON_Limits.Nesting_Too_Deep => Status := Depth_Limit; return;
         when JSON_Limits.Accepted => null;
      end case;
      Code := Normalize_C
        (Input'Address, C.size_t (Input'Length), Output'Address,
         C.size_t (Output'Length), C.size_t (Budget), Count);
      case Code is
         when 0 => Status := OK;
         when 1 => Status := Invalid_JSON;
         when 2 => Status := Memory_Limit;
         when 3 => Status := Output_Limit;
         when 4 => Status := Wrong_Root;
         when others => Status := Internal_Error;
      end case;
      if Status = OK and then Count <= C.size_t (Output'Length) then
         Last := Natural (Count);
      else
         if Status = OK then Status := Internal_Error; end if;
         Output (Output'First .. Output'First - 1
                 + Natural'Min (Natural (Count), Output'Length)) :=
           [others => Character'Val (0)];
      end if;
   end Normalize;
end Native_JSON;

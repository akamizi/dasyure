with Ada.Containers.Indefinite_Vectors;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;

with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_Escaping_Helpers;
with Stabbypossum_Fetch_Pool;
with Stabbypossum_Instance_Policy_Helpers;
with Stabbypossum_JSON_Boundary;
with Stabbypossum_JSON_Helpers;
with Stabbypossum_Log;
with Stabbypossum_S2S_HTTP;
with Stabbypossum_Storage;
with Stabbypossum_URL_Helpers;
with Stabbypossum_Webfinger_Alias_Helpers;
with Stabbypossum_Webfinger_Aliases;

package body Stabbypossum_Instance_Policy_Probe is
   use type Stabbypossum_JSON.Value_Kind;
   use type Stabbypossum_Instance_Policy_Helpers.Probe_Observation;
   use type Stabbypossum_Instance_Policy_Helpers.Policy_Decision;

   package String_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => String);

   type Identity_Probe is record
      Account : Unbounded_String;
      Lookup  : Stabbypossum_Instance_Policy_Helpers.Probe_Observation :=
        Stabbypossum_Instance_Policy_Helpers.Probe_Unknown;
   end record;

   package Identity_Probe_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => Identity_Probe);

   function Parse_JSON
     (Response : Stabbypossum_S2S_HTTP.HTTP_Result;
      Label    : String;
      Value    : out Stabbypossum_JSON.Value) return Boolean
   is
      Payload : Unbounded_String;
      Check : Stabbypossum_JSON_Helpers.JSON_Check_Result;
   begin
      Value := Stabbypossum_JSON.Create_Null;
      if Response.Status /= 200 then
         return False;
      end if;
      Check := Stabbypossum_JSON_Boundary.Roundtrip_Container_Payload
        (To_String (Response.Payload), Label, Payload);
      if not Stabbypossum_JSON_Helpers.JSON_Accepted (Check) then
         return False;
      end if;
      Value := Read (To_String (Payload));
      return Stabbypossum_JSON.Kind (Value) in Stabbypossum_JSON.Object_Value | Stabbypossum_JSON.Array_Value;
   exception
      when others =>
         Value := Stabbypossum_JSON.Create_Null;
         return False;
   end Parse_JSON;

   function Failed_Observation
     (Response : Stabbypossum_S2S_HTTP.HTTP_Result)
      return Stabbypossum_Instance_Policy_Helpers.Probe_Observation
   is
   begin
      if Response.Status = 0 or else Response.Status = 429
        or else Response.Status >= 500
      then
         return Stabbypossum_Instance_Policy_Helpers.Probe_Transient;
      elsif Response.Status = 200 then
         return Stabbypossum_Instance_Policy_Helpers.Probe_Invalid;
      end if;
      return Stabbypossum_Instance_Policy_Helpers.Probe_Unknown;
   end Failed_Observation;

   function Has_String (Items : String_Vectors.Vector; Value : String)
      return Boolean
   is
   begin
      for Item of Items loop
         if Item = Value then
            return True;
         end if;
      end loop;
      return False;
   end Has_String;

   procedure Load_Identities
     (Config          : Stabbypossum_Server_Config.Server_Config;
      Identities      : in out String_Vectors.Vector;
      Identity_Hosts  : in out String_Vectors.Vector;
      Canonical_Actor : out Unbounded_String;
      Success         : out Boolean)
   is
      Admin_UID : constant String := To_String (Config.Admin_Account);
      Canonical_Host : constant String :=
        Stabbypossum_URL_Helpers.Normalize_Host (To_String (Config.Host));
      Admin : Stabbypossum_Storage.User;
   begin
      Identities.Clear;
      Identity_Hosts.Clear;
      Canonical_Actor := Null_Unbounded_String;
      Success := Admin_UID /= ""
        and then Stabbypossum_Instance_Policy_Helpers.Valid_Probe_Host
          (Canonical_Host)
        and then Stabbypossum_Storage.Open_User (Config, Admin_UID, Admin);
      if not Success then
         return;
      end if;

      Identities.Append (Admin_UID & "@" & Canonical_Host);
      Identity_Hosts.Append (Canonical_Host);
      Canonical_Actor := Admin.Actor;

      declare
         Aliases : constant Stabbypossum_JSON.Value :=
           Stabbypossum_Webfinger_Aliases.List_JSON (Admin);
         Items : Stabbypossum_JSON.Value;
      begin
         if Stabbypossum_JSON.Kind (Aliases) /= Stabbypossum_JSON.Array_Value then
            return;
         end if;
         Items := Stabbypossum_JSON.Get (Aliases);
         for Index in 1 .. Length (Items) loop
            declare
               Item : constant Stabbypossum_JSON.Value := Get (Items, Index);
            begin
               if Stabbypossum_JSON.Kind (Item) = Stabbypossum_JSON.String_Value then
                  declare
                     Account : constant String := String'(Stabbypossum_JSON.Get (Item));
                  begin
                     if Stabbypossum_Webfinger_Alias_Helpers.Valid (Account) then
                        declare
                           Normal : constant String :=
                             Stabbypossum_Webfinger_Alias_Helpers.Normalize
                               (Account);
                           Host : constant String :=
                             Stabbypossum_URL_Helpers.Normalize_Host
                               (Stabbypossum_Webfinger_Alias_Helpers.Host
                                  (Normal));
                        begin
                           if not Has_String (Identities, Normal) then
                              Identities.Append (Normal);
                           end if;
                           if Stabbypossum_Instance_Policy_Helpers.Valid_Probe_Host
                             (Host)
                             and then not Has_String (Identity_Hosts, Host)
                           then
                              Identity_Hosts.Append (Host);
                           end if;
                        end;
                     end if;
                  end;
               end if;
            end;
         end loop;
      end;
   exception
      when others =>
         Identities.Clear;
         Identity_Hosts.Clear;
         Canonical_Actor := Null_Unbounded_String;
         Success := False;
   end Load_Identities;

   function Domain_Blocks_Probe
     (Remote_Base    : String;
      Identity_Hosts : String_Vectors.Vector)
      return Stabbypossum_Instance_Policy_Helpers.Probe_Observation
   is
      Response : constant Stabbypossum_S2S_HTTP.HTTP_Result :=
        Stabbypossum_S2S_HTTP.Plain_Get_JSON
          (Remote_Base & "/api/v1/instance/domain_blocks", Timeout => 8.0);
      Root : Stabbypossum_JSON.Value;
      Malformed : Boolean := False;
   begin
      if not Parse_JSON (Response, "instance-policy-domain-blocks", Root)
        or else Stabbypossum_JSON.Kind (Root) /= Stabbypossum_JSON.Array_Value
      then
         return Failed_Observation (Response);
      end if;

      declare
         Blocks : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Get (Root);
      begin
         for Index in 1 .. Length (Blocks) loop
            declare
               Block : constant Stabbypossum_JSON.Value := Get (Blocks, Index);
               Domain : constant String :=
                 Stabbypossum_URL_Helpers.Normalize_Host
                   (Stabbypossum_JSON.String_Field (Block, "domain"));
               Severity : constant String :=
                 Stabbypossum_JSON.String_Field (Block, "severity");
               Covers_Local : Boolean := False;
            begin
               if Stabbypossum_JSON.Kind (Block) /= Stabbypossum_JSON.Object_Value
                 or else not Stabbypossum_Instance_Policy_Helpers.Valid_Probe_Host
                   (Domain)
               then
                  Malformed := True;
               else
                  for Local_Host of Identity_Hosts loop
                     Covers_Local := Covers_Local
                       or else Stabbypossum_Instance_Policy_Helpers
                         .Domain_Covers_Host (Domain, Local_Host);
                  end loop;
                  if Covers_Local then
                     if Severity = "suspend" then
                        return Stabbypossum_Instance_Policy_Helpers.Probe_Suspended;
                     elsif Severity in "silence" | "limit" then
                        return Stabbypossum_Instance_Policy_Helpers.Probe_Limited;
                     else
                        Malformed := True;
                     end if;
                  end if;
               end if;
            end;
         end loop;
      end;
      return
        (if Malformed
         then Stabbypossum_Instance_Policy_Helpers.Probe_Invalid
         else Stabbypossum_Instance_Policy_Helpers.Probe_Clear);
   exception
      when others =>
         return Stabbypossum_Instance_Policy_Helpers.Probe_Invalid;
   end Domain_Blocks_Probe;

   function Account_Observation
     (Account         : Stabbypossum_JSON.Value;
      Expected_Account : String;
      Canonical_Actor : String;
      Exact_Only      : Boolean)
      return Stabbypossum_Instance_Policy_Helpers.Probe_Observation
   is
      Acct : constant String := Stabbypossum_JSON.String_Field (Account, "acct");
      URL  : constant String := Stabbypossum_JSON.String_Field (Account, "url");
      URI  : constant String := Stabbypossum_JSON.String_Field (Account, "uri");
      Found : constant Boolean :=
        Acct = Expected_Account
        or else
          (not Exact_Only
           and then Canonical_Actor /= ""
           and then (URL = Canonical_Actor or else URI = Canonical_Actor));
   begin
      return Stabbypossum_Instance_Policy_Helpers.Observation_From_Account
        (Found,
         Stabbypossum_JSON.Boolean_Field (Account, "limited"),
         Stabbypossum_JSON.Boolean_Field (Account, "suspended"));
   end Account_Observation;

   function Lookup_One
     (Remote_Base     : String;
      Identity        : String;
      Canonical_Actor : String)
      return Stabbypossum_Instance_Policy_Helpers.Probe_Observation
   is
      Response : constant Stabbypossum_S2S_HTTP.HTTP_Result :=
        Stabbypossum_S2S_HTTP.Plain_Get_JSON
          (Remote_Base & "/api/v1/accounts/lookup?acct="
           & Stabbypossum_Escaping_Helpers.URL_Query_Encode (Identity),
           Timeout => 8.0);
      Root : Stabbypossum_JSON.Value;
   begin
      if not Parse_JSON (Response, "instance-policy-account-lookup", Root)
        or else Stabbypossum_JSON.Kind (Root) /= Stabbypossum_JSON.Object_Value
      then
         return Failed_Observation (Response);
      end if;
      return Account_Observation
        (Root, Identity, Canonical_Actor, Exact_Only => False);
   exception
      when others =>
         return Stabbypossum_Instance_Policy_Helpers.Probe_Invalid;
   end Lookup_One;

   function Search_One
     (Remote_Base : String;
      Identity    : String)
      return Stabbypossum_Instance_Policy_Helpers.Probe_Observation
   is
      Response : constant Stabbypossum_S2S_HTTP.HTTP_Result :=
        Stabbypossum_S2S_HTTP.Plain_Get_JSON
          (Remote_Base & "/api/v2/search?q="
           & Stabbypossum_Escaping_Helpers.URL_Query_Encode ("@" & Identity)
           & "&type=accounts&resolve=false&limit=5",
           Timeout => 8.0);
      Root : Stabbypossum_JSON.Value;
   begin
      if not Parse_JSON (Response, "instance-policy-account-search", Root)
        or else Stabbypossum_JSON.Kind (Root) /= Stabbypossum_JSON.Object_Value
        or else not Stabbypossum_JSON.Has_Field (Root, "accounts")
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Root, "accounts"))
          /= Stabbypossum_JSON.Array_Value
      then
         return Failed_Observation (Response);
      end if;

      declare
         Accounts : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (Root, "accounts");
      begin
         for Index in 1 .. Length (Accounts) loop
            declare
               Observation : constant
                 Stabbypossum_Instance_Policy_Helpers.Probe_Observation :=
                   Account_Observation
                     (Get (Accounts, Index), Identity, "", Exact_Only => True);
            begin
               if Observation /= Stabbypossum_Instance_Policy_Helpers.Probe_Unknown
               then
                  return Observation;
               end if;
            end;
         end loop;
      end;
      return Stabbypossum_Instance_Policy_Helpers.Probe_Unknown;
   exception
      when others =>
         return Stabbypossum_Instance_Policy_Helpers.Probe_Invalid;
   end Search_One;

   function Software_Metadata (Remote_Base : String) return String is
      Expected_Host : constant String :=
        Stabbypossum_URL_Helpers.Normalize_Host
          (Stabbypossum_URL_Helpers.Hostname_From_URL (Remote_Base));
      Discovery_Response : constant Stabbypossum_S2S_HTTP.HTTP_Result :=
        Stabbypossum_S2S_HTTP.Plain_Get_JSON
          (Remote_Base & "/.well-known/nodeinfo", Timeout => 8.0);
      Discovery : Stabbypossum_JSON.Value;
   begin
      if not Parse_JSON
        (Discovery_Response, "instance-policy-nodeinfo-discovery", Discovery)
        or else Stabbypossum_JSON.Kind (Discovery) /= Stabbypossum_JSON.Object_Value
        or else not Stabbypossum_JSON.Has_Field (Discovery, "links")
        or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Discovery, "links"))
          /= Stabbypossum_JSON.Array_Value
      then
         return "unknown";
      end if;

      declare
         Links : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (Discovery, "links");
      begin
         for Index in 1 .. Length (Links) loop
            declare
               Link : constant Stabbypossum_JSON.Value := Get (Links, Index);
               Rel  : constant String := Stabbypossum_JSON.String_Field (Link, "rel");
               Href : constant String := Stabbypossum_JSON.String_Field (Link, "href");
            begin
               if Href'Length <= Stabbypossum_URL_Helpers.Max_URL_Length
                 and then Stabbypossum_URL_Helpers.Normalize_Host
                   (Stabbypossum_URL_Helpers.Hostname_From_URL (Href)) =
                     Expected_Host
                 and then Ada.Strings.Fixed.Index (Rel, "nodeinfo") /= 0
                 and then Href'Length >= 8
                 and then Href (Href'First .. Href'First + 7) = "https://"
               then
                  declare
                     Node_Response : constant Stabbypossum_S2S_HTTP.HTTP_Result :=
                       Stabbypossum_S2S_HTTP.Plain_Get_JSON (Href, Timeout => 8.0);
                     Node : Stabbypossum_JSON.Value;
                  begin
                     if Parse_JSON
                       (Node_Response, "instance-policy-nodeinfo", Node)
                       and then Stabbypossum_JSON.Kind (Node) = Stabbypossum_JSON.Object_Value
                       and then Stabbypossum_JSON.Has_Field (Node, "software")
                       and then Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Node, "software")) =
                         Stabbypossum_JSON.Object_Value
                     then
                        declare
                           Software : constant Stabbypossum_JSON.Value := Stabbypossum_JSON.Field (Node,
                             "software");
                           Name : constant String :=
                             Stabbypossum_JSON.String_Field
                               (Software, "name", "unknown");
                           Version : constant String :=
                             Stabbypossum_JSON.String_Field (Software, "version");
                        begin
                           declare
                              Result : constant String :=
                                (if Version = ""
                                 then Name else Name & " " & Version);
                           begin
                              return
                                (if Result'Length <= 256 then Result
                                 else Result
                                   (Result'First .. Result'First + 255));
                           end;
                        end;
                     end if;
                  end;
               end if;
            end;
         end loop;
      end;
      return "unknown";
   exception
      when others =>
         return "unknown";
   end Software_Metadata;

   function Process
     (Config      : Stabbypossum_Server_Config.Server_Config;
      Remote_Host : String) return Boolean
   is
      Host : constant String :=
        Stabbypossum_URL_Helpers.Normalize_Host (Remote_Host);
      Remote_Base : constant String := "https://" & Host;
      Identities : String_Vectors.Vector;
      Identity_Hosts : String_Vectors.Vector;
      Probes : Identity_Probe_Vectors.Vector;
      Canonical_Actor : Unbounded_String;
      Loaded : Boolean := False;
      Report : Stabbypossum_Instance_Policy_Helpers.Probe_Report;
      Software : Unbounded_String := To_Unbounded_String ("unknown");
      Applied : Integer := -1;

      function Restricted
        (Observation : Stabbypossum_Instance_Policy_Helpers.Probe_Observation)
         return Boolean
      is (Observation in
            Stabbypossum_Instance_Policy_Helpers.Probe_Limited
            | Stabbypossum_Instance_Policy_Helpers.Probe_Suspended);
   begin
      if not Stabbypossum_Instance_Policy_Helpers.Valid_Probe_Host (Host)
        or else Host = Stabbypossum_URL_Helpers.Normalize_Host
          (To_String (Config.Host))
      then
         return True;
      end if;

      if Stabbypossum_Storage.Is_Instance_Administratively_Passed
        (Config, Remote_Base)
      then
         Stabbypossum_Log.Debug_XULF
           (Context => "instance_policy.probe",
            Event   => "skipped",
            Reason  => "administrator-pass",
            File    => "src/activitypub/stabbypossum_instance_policy_probe.adb",
            Line    => 1,
            Site    => "xulf-79aa6ea1-6d71-4be4-ac0c-53ea3ef2f9b1",
            Extra   =>
              Stabbypossum_Log.Field ("action", "skip-instance-policy-probe")
              & Stabbypossum_Log.Field ("remote-host", Host)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "action,remote-host,retry");
         return True;
      end if;

      Load_Identities
        (Config, Identities, Identity_Hosts, Canonical_Actor, Loaded);
      if not Loaded then
         return False;
      end if;

      Report.Domain_Blocks := Domain_Blocks_Probe
        (Remote_Base, Identity_Hosts);
      if not Restricted (Report.Domain_Blocks) then
         --  The lookups of every identity are asked together, and so are
         --  the searches after them; each answer is then merged in order,
         --  stopping at the first restriction as when they were asked one
         --  at a time.
         declare
            Count : constant Natural := Natural (Identities.Length);
            Accounts : array (1 .. Count) of Unbounded_String;
            Lookups, Searches : array (1 .. Count) of
              Stabbypossum_Instance_Policy_Helpers.Probe_Observation :=
                [others => Stabbypossum_Instance_Policy_Helpers.Probe_Unknown];
            Wanted : array (1 .. Count) of Boolean := [others => False];
            Actor : constant String := To_String (Canonical_Actor);

            procedure Look (Index : Positive) is
            begin
               Lookups (Index) :=
                 Lookup_One (Remote_Base, To_String (Accounts (Index)), Actor);
            end Look;

            procedure Search (Index : Positive) is
            begin
               if Wanted (Index) then
                  Searches (Index) :=
                    Search_One (Remote_Base, To_String (Accounts (Index)));
               end if;
            end Search;
         begin
            for Index in 1 .. Count loop
               Accounts (Index) := To_Unbounded_String (Identities (Index));
            end loop;
            Stabbypossum_Fetch_Pool.Run_All (Count, Look'Access);
            for Index in 1 .. Count loop
               Report.Account_Lookup :=
                 Stabbypossum_Instance_Policy_Helpers.Merge_Account_Observation
                   (Report.Account_Lookup, Lookups (Index));
               Probes.Append
                 (Identity_Probe'(Account => Accounts (Index),
                   Lookup  => Lookups (Index)));
               exit when Restricted (Report.Account_Lookup);
            end loop;

            if not Restricted (Report.Account_Lookup) then
               for Index in 1 .. Natural (Probes.Length) loop
                  Wanted (Index) := Probes (Index).Lookup not in
                    Stabbypossum_Instance_Policy_Helpers.Probe_Clear
                    | Stabbypossum_Instance_Policy_Helpers.Probe_Limited
                    | Stabbypossum_Instance_Policy_Helpers.Probe_Suspended;
               end loop;
               Stabbypossum_Fetch_Pool.Run_All (Count, Search'Access);
               for Index in 1 .. Count loop
                  if Wanted (Index) then
                     Report.Account_Search :=
                       Stabbypossum_Instance_Policy_Helpers
                         .Merge_Account_Observation
                           (Report.Account_Search, Searches (Index));
                     exit when Restricted (Report.Account_Search);
                  end if;
               end loop;
            end if;
         end;
      end if;

      if Stabbypossum_Instance_Policy_Helpers.Decide (Report)
        = Stabbypossum_Instance_Policy_Helpers.Policy_Opaque
      then
         Software := To_Unbounded_String (Software_Metadata (Remote_Base));
      end if;

      Applied := Stabbypossum_Storage.Instance_Apply_Probe_Report
        (Config, Host, To_String (Software), Report);
      Stabbypossum_Log.Debug_XULF
        (Context => "instance_policy.probe",
         Event   => "completed",
         Reason  =>
           (if Applied = 0 then "probe-report-persisted"
            else "probe-report-persist-failed"),
         File    => "src/activitypub/stabbypossum_instance_policy_probe.adb",
         Line    => 1,
         Site    => "xulf-6bcc09ea-81dc-4a90-93d7-c39bcdb10f36",
         Extra   =>
           Stabbypossum_Log.Field ("action", "probe-instance-policy")
           & Stabbypossum_Log.Field ("remote-host", Host)
           & Stabbypossum_Log.Field
             ("identity-count", Natural (Identities.Length))
           & Stabbypossum_Log.Field
             ("decision",
              Stabbypossum_Instance_Policy_Helpers.Policy_Decision'Image
                (Stabbypossum_Instance_Policy_Helpers.Decide (Report)))
           & Stabbypossum_Log.Field ("success", Boolean'Image (Applied = 0))
           & Stabbypossum_Log.Field
             ("retry", (if Applied = 0 then "false" else "true")),
         Required_Fields =>
           "action,remote-host,identity-count,decision,success,retry");
      return Applied = 0;
   exception
      when others =>
         return False;
   end Process;

end Stabbypossum_Instance_Policy_Probe;
